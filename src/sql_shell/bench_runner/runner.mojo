# The run: for each query, DuckDB's answer, the komira arm's answer, the check
# between them, and only then the timing.
#
#   1. DuckDB runs the query in JSON mode: the reference rows.
#   2. The arm runs it with rows materialized. Refused, failed to bind or
#      failed to execute: the cell records that and nothing is timed.
#   3. The rows are compared by signature (exact for integers and text, a
#      relative tolerance for floats) and, for a query with ORDER BY, checked
#      for order. A mismatch is a cell that failed, with the cause named, and
#      nothing is timed.
#   4. Only a verified query is timed: warm (sweeps of reps) and, when the host
#      can drop its file cache, cold (the cache dropped before every rep). Both
#      engines run at the thread count and memory limit of the settings. Every
#      run is recorded with its time and its page faults, the first of each
#      sweep included, and so is the check run of step 2 and 3 as the first run
#      of each engine (the cold result takes its first cold rep instead). The
#      report package says what the cell's first-run and steady-state figures
#      are made of (`STEADY_STATE_DEFINITION`).
#
# Warm and cold are two results because the result model holds one number of
# reps per run and no temperature; each is a `BenchResult` of its own.

from bench_data import DatasetManifest
from bench_duckdb import (
    BenchClock,
    FetchResult,
    DuckDbSession,
    DuckDbTransport,
    FairnessSettings,
    ResultSet,
    ResultSignature,
    check_order,
    compare_signatures,
    signature_of,
)
from bench_report import (
    BenchResult,
    Cell as ReportCell,
    CheckRuns,
    FirstRun,
    Environment,
    RunInfo,
    STATISTIC_MIN_OF_SWEEP_MEDIAN,
    Side,
    StageOutcome,
    ValueVerdict as ReportVerdict,
    validate_result,
)
from bench_plan_index import TableBinding, scale_of, tables_of

from .arm import ARM_BIND_FAIL, ARM_EXEC_FAIL, ARM_REFUSED, ArmAnswer, ArmIdentity, EngineArm, LANE_IN_PROCESS
from .cache import CacheDropper
from .measure import CheckRun, EngineRuns, KomiraCheck, Sweeps, check_komira, duckdb_check_run, measure
from .query import QuerySpec
from .settings import HostFacts, RunInputs, RunSettings
from .values import values_only_rows

comptime CAUSE_NOT_RUN: String = "komira did not run"
comptime CAUSE_WRONG_ANSWER: String = "answer differs from duckdb"
comptime CAUSE_WRONG_ORDER: String = "rows not in ORDER BY order"


struct QueryOutcome(Copyable, Movable):
    """What happened to one query, for the console: its key, the digest of its
    text, how the arm ended (`stage`, as the result writes it), whether the
    values matched, and `note`: the construct of a refusal, the engine's
    message of a failure, or the first reason of a mismatch."""

    var key: String
    var sha256: String
    var stage: String
    var value: String
    var timed: Bool
    var note: String

    def __init__(
        out self,
        var key: String,
        var sha256: String,
        var stage: String,
        var value: String,
        timed: Bool,
        var note: String,
    ):
        self.key = key^
        self.sha256 = sha256^
        self.stage = stage^
        self.value = value^
        self.timed = timed
        self.note = note^


struct RunOutput(Copyable, Movable):
    """Everything a run produced: the warm result, the cold result when cold
    was measured (else `cold_note` says why not), one outcome per query in
    order, and what DuckDB read back of the shared settings; `arm`, who the
    arm was (its identity with the blanks filled from the run: the komira
    version and the numbers of the settings), and `values_only`, whether its
    answers were compared by value alone. A run sets those two; a new output
    holds an in-process arm compared exactly."""

    var warm: BenchResult
    var cold: Optional[BenchResult]
    var cold_note: String
    var outcomes: List[QueryOutcome]
    var fairness: FairnessSettings
    var queries: List[QuerySpec]
    var arm: ArmIdentity
    var values_only: Bool

    def __init__(
        out self,
        var warm: BenchResult,
        var cold: Optional[BenchResult],
        var cold_note: String,
        var outcomes: List[QueryOutcome],
        var fairness: FairnessSettings,
        var queries: List[QuerySpec],
    ):
        self.warm = warm^
        self.cold = cold^
        self.cold_note = cold_note^
        self.outcomes = outcomes^
        self.fairness = fairness^
        self.queries = queries^
        self.arm = ArmIdentity(String(LANE_IN_PROCESS), String(""), String(""), String(""), String(""))
        self.values_only = False


def _single_quoted(text: String) -> String:
    return String("'") + text.replace(String("'"), String("''")) + String("'")


def _double_quoted(text: String) -> String:
    return String('"') + text.replace(String('"'), String('""')) + String('"')


def register_duckdb[T: DuckDbTransport](mut session: DuckDbSession[T], tables: List[TableBinding]) raises:
    """One view per table over its Parquet file."""
    for i in range(len(tables)):
        var sql = (
            String("CREATE OR REPLACE VIEW ")
            + _double_quoted(tables[i].name)
            + String(" AS SELECT * FROM read_parquet(")
            + _single_quoted(tables[i].path)
            + String(")")
        )
        var t = session.run_timed(sql)
        if not t.ok():
            raise Error("duckdb cannot register " + tables[i].name + ": " + t.error)


def _validate_queries(queries: List[QuerySpec], manifest: DatasetManifest) raises:
    if len(queries) == 0:
        raise Error("a run needs at least one query")
    for i in range(len(queries)):
        queries[i].validate()
        if queries[i].dataset != manifest.name:
            raise Error(
                "query " + queries[i].key() + " reads dataset " + queries[i].dataset
                + ", the run's dataset is " + manifest.name
            )
        for j in range(i):
            if queries[j].key() == queries[i].key():
                raise Error("query " + queries[i].key() + " is listed twice")


struct _Checked(Copyable, Movable):
    """The result of the check step for one query."""

    var stage: StageOutcome
    var verdict: ReportVerdict
    var rows: Int64
    var verified: Bool
    var note: String

    def __init__(
        out self,
        var stage: StageOutcome,
        var verdict: ReportVerdict,
        rows: Int64,
        verified: Bool,
        var note: String,
    ):
        self.stage = stage^
        self.verdict = verdict^
        self.rows = rows
        self.verified = verified
        self.note = note^


def _checked(query: QuerySpec, answer: ArmAnswer, reference_rows: ResultSet, values_only: Bool) raises -> _Checked:
    if answer.kind == ARM_REFUSED:
        return _Checked(
            StageOutcome.unsupported(answer.detail.copy()),
            ReportVerdict.unverified(String(CAUSE_NOT_RUN)),
            Int64(0),
            False,
            answer.detail.copy(),
        )
    if answer.kind == ARM_BIND_FAIL:
        return _Checked(
            StageOutcome.bind_fail(),
            ReportVerdict.unverified(String(CAUSE_NOT_RUN)),
            Int64(0),
            False,
            answer.detail.copy(),
        )
    if answer.kind == ARM_EXEC_FAIL:
        return _Checked(
            StageOutcome.exec_fail(),
            ReportVerdict.unverified(String(CAUSE_NOT_RUN)),
            Int64(0),
            False,
            answer.detail.copy(),
        )
    var got: ResultSignature
    var reference: ResultSignature
    if values_only:
        got = signature_of(values_only_rows(answer.rows))
        reference = signature_of(values_only_rows(reference_rows))
    else:
        got = signature_of(answer.rows)
        reference = signature_of(reference_rows)
    var verdict = compare_signatures(got, reference)
    if not verdict.identical:
        return _Checked(
            StageOutcome.exec_fail(),
            ReportVerdict.unverified(String(CAUSE_WRONG_ANSWER)),
            Int64(0),
            False,
            verdict.reasons[0].copy(),
        )
    if len(query.order_keys) > 0:
        var order = check_order(answer.rows, query.order_keys)
        if not order.ok:
            return _Checked(
                StageOutcome.exec_fail(),
                ReportVerdict.unverified(String(CAUSE_WRONG_ORDER)),
                Int64(0),
                False,
                order.label(),
            )
    var matched = ReportVerdict.identical()
    if verdict.departed():
        # equal values and an allowed departure of the declared types: timed
        # like any verified answer, and recorded as DEPARTURE, never IDENTICAL
        matched = ReportVerdict.departure(verdict.departures[0].copy())
    return _Checked(
        StageOutcome.exec_ok(),
        matched^,
        Int64(answer.rows.row_count()),
        True,
        String(""),
    )


def _filled_identity(var identity: ArmIdentity, inputs: RunInputs, settings: RunSettings) -> ArmIdentity:
    """`identity` with an empty version taken as the run's komira version and
    an empty thread count or memory limit as the number the settings gave."""
    if identity.version.byte_length() == 0:
        identity.version = inputs.host.komira_version.copy()
    if identity.threads.byte_length() == 0:
        identity.threads = String(settings.threads)
    if identity.memory_limit.byte_length() == 0:
        identity.memory_limit = String(settings.memory_limit_bytes) + String(" bytes")
    return identity^


def _run_info(
    settings: RunSettings, scale_kind: String, scale_value: Int64, sweeps: Int, reps: Int
) -> RunInfo:
    return RunInfo(
        String("both"),
        scale_kind.copy(),
        scale_value,
        sweeps,
        reps,
        String(STATISTIC_MIN_OF_SWEEP_MEDIAN),
        Int64(settings.threads),
        settings.pass_max,
    )


def _environment(inputs: RunInputs) -> Environment:
    return Environment(
        inputs.host.hostclass.copy(),
        inputs.host.cpu_model.copy(),
        inputs.host.cores,
        inputs.host.mem_total_bytes,
        inputs.host.os.copy(),
        inputs.host.komira_version.copy(),
        inputs.duckdb.copy(),
        inputs.lock_sha256.copy(),
    )


def _first_run_of(run: CheckRun) -> Optional[FirstRun]:
    """A check run as the record kept for a cell that is not timed, or nothing
    when the clock could not resolve it."""
    if not run.resolved:
        return Optional[FirstRun]()
    var minor = Optional[Int64]()
    var major = Optional[Int64]()
    if run.faults:
        minor = Optional[Int64](run.faults.value().minor)
        major = Optional[Int64](run.faults.value().major)
    return Optional[FirstRun](FirstRun(run.ms, minor^, major^))


def _untimed_cell(
    query: QuerySpec,
    checked: _Checked,
    reps: Int,
    pass_max: Float64,
    komira_check: CheckRun,
    duckdb_check: CheckRun,
) raises -> ReportCell:
    """A cell that is not timed (refused, failed or a wrong answer). Its check
    runs were executed all the same, so they are kept as its first runs; the
    cell stays unverified."""
    var kept = Optional[CheckRuns]()
    var k = _first_run_of(komira_check)
    var d = _first_run_of(duckdb_check)
    if Bool(k) or Bool(d):
        kept = Optional[CheckRuns](CheckRuns(k^, d^))
    return ReportCell.build(
        query.key(),
        query.suite.copy(),
        reps,
        checked.stage.copy(),
        Optional[Side](),
        Optional[Side](),
        checked.verdict.copy(),
        pass_max,
        kept^,
    )


def _side_of(
    who: String, query: QuerySpec, rows: Int64, runs: EngineRuns, first: Optional[CheckRun]
) raises -> Side:
    """The side for one engine. With a `first` (the run that checked the
    answer) that run is the side's first run. Without one (a cold result,
    where every rep starts from a dropped cache and a fresh context, so the
    check run is not what a cold first query is), the first run is the first
    rep of the first sweep, which stays in the sweeps too. The faults are kept
    only when the first run and every sweep run had a reading."""
    var first_ms = Float64(0.0)
    var first_minor = Optional[Int64]()
    var first_major = Optional[Int64]()
    var counted = len(runs.minor) > 0
    if first:
        ref f = first.value()
        if not f.resolved:
            raise Error("the " + who + " time of the first run of " + query.key() + " is below the clock resolution; use a larger dataset")
        first_ms = f.ms
        if f.faults:
            first_minor = Optional[Int64](f.faults.value().minor)
            first_major = Optional[Int64](f.faults.value().major)
        else:
            counted = False
    else:
        first_ms = runs.ms[0][0]
        if counted:
            first_minor = Optional[Int64](runs.minor[0][0])
            first_major = Optional[Int64](runs.major[0][0])
    if not counted:
        return Side.from_sweeps(rows, runs.ms.copy(), Optional[Float64](first_ms))
    return Side.from_sweeps(
        rows, runs.ms.copy(), Optional[Float64](first_ms), runs.minor.copy(), runs.major.copy(),
        first_minor^, first_major^,
    )


def _timed_cell(
    query: QuerySpec,
    checked: _Checked,
    sweeps: Sweeps,
    reps: Int,
    pass_max: Float64,
    komira_first: Optional[CheckRun],
    duckdb_first: Optional[CheckRun],
) raises -> ReportCell:
    return ReportCell.build(
        query.key(),
        query.suite.copy(),
        reps,
        StageOutcome.exec_ok(),
        Optional[Side](_side_of(String("komira"), query, checked.rows, sweeps.komira, komira_first)),
        Optional[Side](_side_of(String("duckdb"), query, checked.rows, sweeps.duckdb, duckdb_first)),
        checked.verdict.copy(),
        pass_max,
    )


def run_queries[
    T: DuckDbTransport, A: EngineArm, D: CacheDropper
](
    mut session: DuckDbSession[T],
    mut arm: A,
    mut dropper: D,
    clock: BenchClock,
    queries: List[QuerySpec],
    inputs: RunInputs,
    settings: RunSettings,
) raises -> RunOutput:
    """Run `queries` as described at the top of this file. The session is
    started here with the settings' thread count and memory limit, the dataset
    is registered in DuckDB as one view per table and handed to the arm, and
    the arm is asked for the same two numbers. `clock` times the arm; the
    session has its own. The caller closes the session and the arm.

    Raises on a fault of the run (an unusable setting, a DuckDB that cannot
    answer a query, an arm that cannot be prepared, a time too short to
    measure). A query the arm refuses or answers wrongly is a cell, not a
    raise."""
    settings.validate()
    inputs.manifest.validate()
    _validate_queries(queries, inputs.manifest)
    var tables = tables_of(inputs.manifest, inputs.cache_dir)
    var files = List[String]()
    for i in range(len(tables)):
        files.append(tables[i].path.copy())
    var scale = scale_of(inputs.manifest)

    var fairness = session.start(settings.threads, settings.memory_limit_bytes)
    register_duckdb(session, tables)
    arm.prepare(tables, settings.threads, settings.memory_limit_bytes)
    var identity = _filled_identity(arm.identity(), inputs, settings)
    var values_only = arm.values_only()

    var cold_on = settings.cold_sweeps > 0
    var cold_note = String("")
    if cold_on:
        if not dropper.can_drop():
            cold_on = False
            cold_note = String("the host has no way to drop its file cache")
        else:
            try:
                dropper.drop(files)
            except e:
                cold_on = False
                cold_note = String("dropping the file cache failed: ") + String(e)

    var warm_cells = List[ReportCell]()
    var cold_cells = List[ReportCell]()
    var outcomes = List[QueryOutcome]()
    for i in range(len(queries)):
        ref q = queries[i]
        # The check run is the first execution of the query on each engine: it
        # is timed, with its page faults, and recorded as the first run. Which
        # engine goes first alternates by the query's position (DuckDB for the
        # first, third, ...; the arm for the second, ...), so neither always
        # pays the reads of a cold page cache.
        var reference: FetchResult
        var komira_check: KomiraCheck
        if i % 2 == 0:
            reference = session.fetch(q.text)
            if not reference.ok():
                raise Error("duckdb failed on " + q.key() + ": " + reference.error)
            komira_check = check_komira(arm, q, clock)
        else:
            komira_check = check_komira(arm, q, clock)
            reference = session.fetch(q.text)
            if not reference.ok():
                raise Error("duckdb failed on " + q.key() + ": " + reference.error)
        var duckdb_check = duckdb_check_run(reference)
        ref answer = komira_check.answer
        var checked = _checked(q, answer, reference.rows, values_only)
        if checked.verified:
            var w = measure(
                session, arm, dropper, clock, q, files,
                tables, settings.threads, settings.memory_limit_bytes, checked.rows,
                settings.warm_sweeps, settings.warm_reps, False,
            )
            warm_cells.append(
                _timed_cell(
                    q, checked, w, settings.warm_reps, settings.pass_max,
                    Optional[CheckRun](komira_check.run.copy()), Optional[CheckRun](duckdb_check.copy()),
                )
            )
            if cold_on:
                var c = measure(
                    session, arm, dropper, clock, q, files,
                    tables, settings.threads, settings.memory_limit_bytes, checked.rows,
                    settings.cold_sweeps, settings.cold_reps, True,
                )
                cold_cells.append(
                    _timed_cell(
                        q, checked, c, settings.cold_reps, settings.pass_max, Optional[CheckRun](), Optional[CheckRun]()
                    )
                )
        else:
            warm_cells.append(
                _untimed_cell(q, checked, settings.warm_reps, settings.pass_max, komira_check.run, duckdb_check)
            )
            if cold_on:
                cold_cells.append(
                    _untimed_cell(q, checked, settings.cold_reps, settings.pass_max, komira_check.run, duckdb_check)
                )
        outcomes.append(
            QueryOutcome(
                q.key(), q.sha256(), checked.stage.text(), checked.verdict.text(), checked.verified, checked.note.copy()
            )
        )

    var warm = BenchResult(
        _run_info(settings, scale.kind, scale.value, settings.warm_sweeps, settings.warm_reps),
        _environment(inputs),
        warm_cells^,
    )
    validate_result(warm)
    var cold = Optional[BenchResult]()
    if cold_on:
        var r = BenchResult(
            _run_info(settings, scale.kind, scale.value, settings.cold_sweeps, settings.cold_reps),
            _environment(inputs),
            cold_cells^,
        )
        validate_result(r)
        cold = Optional[BenchResult](r^)
    var out = RunOutput(warm^, cold^, cold_note^, outcomes^, fairness^, queries.copy())
    out.arm = identity^
    out.values_only = values_only
    return out^
