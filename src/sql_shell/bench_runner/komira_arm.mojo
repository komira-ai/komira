# The komira engine as the runner's arm: SQL text in, record batches out, over
# a `SqlEngine` (sql_run: the SQL is bound against the catalog it holds, and the
# plan runs on sdk_exec's `EngineContext`, which holds no table).
#
#   prepare  builds one context with the run's thread count and memory limit
#            (`EngineOptions.worker_count` and `memory_budget_bytes`) and
#            registers every table as a Parquet table. A table the engine cannot
#            register ends the run (a raise naming the table): the arm cannot be
#            set up.
#   run      hands `query.text` to sql_run's `run_sql`. Batches become the answer: the
#            typed rows (convert.mojo) when `materialize`, the row count alone
#            otherwise. A refusal becomes `ArmAnswer.refused(token)` when it
#            says the engine does not serve the query, else a bind or an
#            execution failure (`outcome_of_refusal`).
#   close    drops the context (its workers and its tables). A cold rep closes
#            and prepares again, so nothing the engine cached in its process
#            survives.
#
# THE REFUSAL TOKEN. The result records a refusal as `UNSUPPORTED:<token>` and
# refuses a token that holds a slash, a backslash or a control character (a
# detail is text about a query, never a place on a machine), while an engine's
# message may name a file. The token is therefore `<step>.<CODE>`: the step
# that refused (`parse`, `bind`, `optimize`, `lower`, `execute`) and the leading
# upper-case code (letters, digits, `_`) that starts the engine's message and
# is followed by a colon, when it has one (`LOWERING_UNCUTTABLE_NODE: ...`), else the step alone. The engine's whole message
# is kept in `last_refusal` for the console, never in the result.
#
# `answer_of_refusal` and `answer_of_outcome` turn a refusal and an engine outcome into
# the answer; `StoredPlanArm` (stored_plan_arm.mojo), which runs a stored plan
# instead of SQL text, answers through them too.

from std.collections import Optional

from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import SqlOutcome
from sql_run.sql_run import SqlEngine, register_parquet, run_sql

from bench_duckdb import FaultCount
from bench_plan_index import TableBinding

from .arm import ArmAnswer, EngineArm
from .convert import RESULT_TYPE_UNSUPPORTED, result_set_of
from .faults import process_faults
from .query import QuerySpec

comptime REFUSAL_RESULT_TYPE: String = "result_type_unsupported"
"""The construct of a run whose result has a column type the conversion lacks."""


def _is_code_byte(c: UInt8) -> Bool:
    return (c >= 0x41 and c <= 0x5A) or (c >= 0x30 and c <= 0x39) or c == 0x5F


comptime OUTCOME_UNSUPPORTED: Int = 0
comptime OUTCOME_BIND_FAILURE: Int = 1
comptime OUTCOME_EXEC_FAILURE: Int = 2


def outcome_of_refusal(step: String, reason: String) -> Int:
    """How a `run_sql` refusal is recorded. The engine reports every failure as
    a refusal naming a step; only the ones that say "this engine does not serve
    this query" are `UNSUPPORTED` (listed as unserved, not counted as
    failures): any parse refusal (the corpus text is valid SQL, so the parser
    lacks the construct), a lowering refusal (`LOWERING_*`), `EXECUTE_UNSUPPORTED_*`,
    `OPTIMIZE_UNRESOLVED_SCALAR`, `STATEMENT_NOT_A_QUERY` and a binder message
    that starts `SQL not supported`. Every other refusal at `bind` is a bind
    failure (an unknown column or table, a bad type) and every other one at
    `optimize`, `lower` or `execute` (an overflow, a denied memory budget, a
    pool not whole) is an execution failure, so an engine fault is never read
    as a missing feature."""
    if step == String("parse"):
        return OUTCOME_UNSUPPORTED
    if (
        reason.startswith(String("LOWERING_"))
        or reason.startswith(String("EXECUTE_UNSUPPORTED"))
        or reason.startswith(String("OPTIMIZE_UNRESOLVED_SCALAR"))
        or reason.startswith(String("STATEMENT_NOT_A_QUERY"))
        or reason.startswith(String("SQL not supported"))
    ):
        return OUTCOME_UNSUPPORTED
    if step == String("bind"):
        return OUTCOME_BIND_FAILURE
    return OUTCOME_EXEC_FAILURE


def refusal_token(step: String, reason: String) -> String:
    """`<step>.<CODE>` for an engine refusal at `step` whose message starts with
    an upper-case code of at least three characters followed by `:`; `step` alone
    otherwise (`SQL syntax error` has no code). Never holds a slash or a control
    character."""
    var b = reason.as_bytes()
    var n = 0
    while n < len(b) and _is_code_byte(b[n]):
        n += 1
    if n >= 3 and n < len(b) and b[n] == 0x3A:
        return step + String(".") + String(reason[byte=0:n])
    return step.copy()


def answer_of_refusal(step: String, reason: String, mut last_refusal: String) -> ArmAnswer:
    """The answer for an engine refusal at `step` with `reason`: the whole
    message `<step>: <reason>` is kept in `last_refusal`, then the refusal is
    recorded by what it means (`outcome_of_refusal`): a named refusal for what
    the engine does not serve, a bind failure or an execution failure."""
    last_refusal = step + String(": ") + reason
    var kind = outcome_of_refusal(step, reason)
    if kind == OUTCOME_BIND_FAILURE:
        return ArmAnswer.bind_failed(last_refusal.copy())
    if kind == OUTCOME_EXEC_FAILURE:
        return ArmAnswer.exec_failed(last_refusal.copy())
    return ArmAnswer.refused(refusal_token(step, reason))


def answer_of_outcome(var outcome: SqlOutcome, materialize: Bool, mut last_refusal: String) -> ArmAnswer:
    """The answer for what the engine returned: a refusal as `answer_of_refusal`
    records it, else the typed rows (convert.mojo) when `materialize`, the row
    count alone otherwise. A result type the conversion lacks is the refusal
    `REFUSAL_RESULT_TYPE`; any other conversion failure an execution failure."""
    if outcome.refusal:
        ref refusal = outcome.refusal.value()
        return answer_of_refusal(refusal.step, refusal.reason, last_refusal)
    if not materialize:
        var n = 0
        for i in range(len(outcome.batches)):
            n += outcome.batches[i].num_rows()
        return ArmAnswer.counted(Int64(n))
    try:
        return ArmAnswer.with_rows(result_set_of(outcome.batches))
    except e:
        var message = String(e)
        if message.startswith(RESULT_TYPE_UNSUPPORTED):
            last_refusal = String("result: ") + message
            return ArmAnswer.refused(String(REFUSAL_RESULT_TYPE))
        return ArmAnswer.exec_failed(message^)


struct KomiraArm(EngineArm):
    """The komira engine, driven through `run_sql`."""

    var _ctx: Optional[SqlEngine]
    var last_refusal: String
    """The engine's whole message of the most recent refusal, `<step>: <reason>`."""
    var prepares: Int
    """How many contexts `prepare` has built (a cold rep builds a new one)."""
    var closes: Int
    """How many contexts `close` has dropped."""

    def __init__(out self):
        self._ctx = None
        self.last_refusal = String("")
        self.prepares = 0
        self.closes = 0

    def label(self) -> String:
        return String("run_sql")

    def faults(self) -> Optional[FaultCount]:
        """The engine runs inside this process, on its own worker threads, so
        the faults of a run are the process's."""
        return process_faults()

    def is_prepared(self) -> Bool:
        return Bool(self._ctx)

    def prepare(mut self, tables: List[TableBinding], threads: Int, memory_limit_bytes: Int) raises:
        if self._ctx:
            self.close()
        var ctx = SqlEngine(EngineOptions(worker_count=threads, memory_budget_bytes=memory_limit_bytes))
        for i in range(len(tables)):
            try:
                register_parquet(ctx, tables[i].name, tables[i].path)
            except e:
                raise Error(
                    "the komira engine cannot register table " + tables[i].name + " (" + tables[i].path + "): " + String(e)
                )
        self._ctx = Optional[SqlEngine](ctx^)
        self.prepares += 1

    def run(mut self, query: QuerySpec, materialize: Bool) raises -> ArmAnswer:
        if not self._ctx:
            raise Error("the komira arm is not prepared")
        var outcome = run_sql(self._ctx.value(), query.text)
        return answer_of_outcome(outcome^, materialize, self.last_refusal)

    def close(mut self) raises:
        if self._ctx:
            self._ctx = None
            self.closes += 1
