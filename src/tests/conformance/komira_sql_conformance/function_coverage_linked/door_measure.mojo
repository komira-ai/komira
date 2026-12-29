"""The `scalar_fn` cases and the probes run through libkomira: the SQL text is
parsed, bound and encoded in the test's process (komira_sql_door) and only the
plan bytes reach the library. A case the plan codec refuses, at the encoder
here or at libkomira's decoder, is no outcome of the library's: it is credited
from codec_refused.tsv (`credited_outcomes`).

`codec_refusals` selects those cases without libkomira: it binds each case
through the door's own catalog, encodes its plan (`plan_to_bytes`) and decodes
the bytes as libkomira does (`plan_envelope_from_bytes`), all in this process.
plan_wire is the codec, not the engine; it is already in this library's
closure, through komira_sql_door. libkomira also passes the session's bound
sources to the decoder; the corpus's tables are registered by their paths and
no case scans a bound source, so the decode here has none to pass."""

from komira_plan_harness import calls_transcendental
from komira_so_door import REFUSED_AT_DECODE
from komira_sql_conformance.function_coverage import (
    CaseRun,
    CodecRefused,
    DoorMeasured,
    Measurement,
    StagedCase,
    answer_outcome,
    called_names,
    coverage_table,
    credited_outcomes,
    refusal_token,
    staged_cases,
    table_names,
)
from komira_sql_door import STEP_ENCODE, STEP_RUN, SqlDoor
from plan_ir.logical_plan import LogicalPlan
from plan_wire import plan_envelope_from_bytes, plan_to_bytes
from runtime_paths import data_path


def libkomira_step_name(step: Int) -> String:
    """The name of a `KOMIRA_STEP_*` (src/so/abi/komira.tsv) as `run_sql`
    names its steps; step 0, `KOMIRA_STEP_NONE`, is the one libkomira gives a
    plan it cannot decode. `step_<n>` for a number the table has not."""
    var names: List[String] = ["decode", "parse", "bind", "optimize", "lower", "execute"]
    if step >= 0 and step < len(names):
        return names[step]
    return String("step_") + String(step)


def with_corpus_tables(var door: SqlDoor) raises -> SqlDoor:
    """`door` with the corpus's tables T and E registered as `t` and `e`."""
    door.register_parquet("t", data_path("scalar_fn_t.parquet"))
    door.register_parquet("e", data_path("scalar_fn_e.parquet"))
    return door^


def _run_refusal(mut door: SqlDoor, sql: String) -> DoorMeasured:
    """libkomira's refusal of `sql`, which it has refused once: a codec
    refusal when it stopped at decode, `refused_<step>` otherwise, and
    `refused_run` when the second run did not refuse."""
    try:
        var plan = door.bind(sql)
        var refusal = door.refusal(plan)
        if refusal.step == REFUSED_AT_DECODE:
            return DoorMeasured(codec=refusal.code, detail=refusal.message)
        return DoorMeasured(String("refused_") + libkomira_step_name(refusal.step))
    except:
        return DoorMeasured(String("refused_run"))


def door_outcome(mut door: SqlDoor, staged: StagedCase) -> DoorMeasured:
    """How `staged` ends through `door`: `equal`, `equal_within_4_ulps`,
    `differs`, `unreadable`, `batches_<n>` (not one result batch) or
    `refused_<step>`; or the plan codec's refusal."""
    var answer = door.ask(staged.sql)
    if answer.refused():
        if answer.step == STEP_ENCODE:
            return DoorMeasured(codec=refusal_token(answer.reason), detail=answer.reason)
        if answer.step == STEP_RUN:
            return _run_refusal(door, staged.sql)
        return DoorMeasured(String("refused_") + answer.step)
    var table = answer.table.take()
    if table.num_chunks() != 1:
        return DoorMeasured(String("batches_") + String(table.num_chunks()))
    var chunks = table.take_chunks()
    return DoorMeasured(answer_outcome(chunks.swap_remove(0), staged.tsv, staged.ordered))


def door_probe(mut door: SqlDoor, name: String) -> String:
    """How `SELECT <name>(k) FROM T` ends through `door`: `refused_<step>`
    (`refused_encode` or `refused_decode` for a plan the codec refuses) or
    `ok`."""
    var sql = "SELECT " + name + "(k) FROM T"
    var answer = door.ask(sql)
    if not answer.refused():
        return String("ok")
    if answer.step == STEP_RUN:
        var m = _run_refusal(door, sql)
        if m.by_codec:
            return String("refused_decode")
        return m.outcome
    return String("refused_") + answer.step


def door_outcomes(mut door: SqlDoor, cases: List[StagedCase]) -> List[DoorMeasured]:
    """`door_outcome` of each of `cases`, in order."""
    var out = List[DoorMeasured]()
    for i in range(len(cases)):
        out.append(door_outcome(door, cases[i]))
    return out^


def case_runs(
    cases: List[StagedCase], measured: List[DoorMeasured], listed: List[CodecRefused]
) raises -> List[CaseRun]:
    """A run per case of `cases`, its outcome credited by `credited_outcomes`."""
    var names = List[String]()
    for i in range(len(cases)):
        names.append(cases[i].name)
    var outcomes = credited_outcomes(names, measured, listed)
    var runs = List[CaseRun]()
    for i in range(len(cases)):
        runs.append(
            CaseRun(cases[i].name, called_names(cases[i].sql), calls_transcendental(cases[i].sql), outcomes[i])
        )
    return runs^


def measure_through_door(mut door: SqlDoor, source: String, listed: List[CodecRefused]) raises -> Measurement:
    """The table of `sql_scalar_fn_spec` in `source`: every staged case and
    every probe run through `door`, which has the corpus's tables; the cases
    the codec refuses credited from `listed`."""
    var cases = staged_cases()
    var runs = case_runs(cases, door_outcomes(door, cases), listed)
    var lines = table_names(source)
    var probes = List[String]()
    for i in range(len(lines)):
        if lines[i].is_probed():
            probes.append(door_probe(door, lines[i].name))
        else:
            probes.append(String(""))
    return coverage_table(lines, runs, probes)


struct CodecRefusal(Copyable, Movable):
    """A case the plan codec refuses: its name, the refusal's token, and the
    codec's message."""

    var case_name: String
    var token: String
    var message: String

    def __init__(out self, case_name: String, token: String, message: String):
        self.case_name = case_name
        self.token = token
        self.message = message


def codec_message(plan: LogicalPlan) -> String:
    """The message of the plan codec's refusal of `plan`, at the encoder or
    at the decoder; "" when the codec carries it."""
    try:
        _ = plan_envelope_from_bytes(plan_to_bytes(plan))
    except e:
        return String(e)
    return String("")


def codec_refusals(door: SqlDoor, cases: List[StagedCase]) -> List[CodecRefusal]:
    """The cases of `cases` whose plan, bound against `door`'s tables, the
    encoder or the decoder refuses, in order. A case that does not parse or
    bind is not the codec's, and is not one of them."""
    var out = List[CodecRefusal]()
    for i in range(len(cases)):
        var message = String("")
        try:
            message = codec_message(door.bind(cases[i].sql))
        except:
            continue
        if message.byte_length() > 0:
            out.append(CodecRefusal(cases[i].name, refusal_token(message), message))
    return out^
