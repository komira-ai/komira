"""The `scalar_fn` cases the plan codec refuses, selected by the codec itself,
and their outcomes through `run_sql`.

`codec_refusals` binds each case in the test's process, as komira_sql_door
does (the footers read afresh for each query), encodes its plan
(`plan_to_bytes`) and decodes the bytes as libkomira does
(`plan_envelope_from_bytes`): a case either step refuses is the codec's.
libkomira also passes the session's bound sources to the decoder; the corpus's
tables are registered by their paths, and no case scans a bound source, so
the decode here has none to pass.
A case that does not parse or bind is not the codec's and is not selected.
`engine_outcome` runs one case through `run_sql`, where the plan never takes
the wire."""

from komira_sql_conformance.function_coverage import (
    StagedCase,
    answer_outcome,
    refusal_token,
)
from parquet_footers.parquet_footers import ParquetFooters, register_parquet_table
from plan_ir.logical_plan import LogicalPlan
from plan_wire import plan_envelope_from_bytes, plan_to_bytes
from runtime_paths import data_path
from sdk_exec.engine_catalog import register_parquet
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_sql import run_sql
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import plan_from_sql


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


def codec_refusals(cases: List[StagedCase]) raises -> List[CodecRefusal]:
    """The cases of `cases` whose bound plan the encoder or the decoder
    refuses, in order, over the corpus's tables T and E."""
    var catalog = SqlCatalog()
    var footers = ParquetFooters()
    register_parquet_table(catalog, "t", data_path("scalar_fn_t.parquet"), footers)
    register_parquet_table(catalog, "e", data_path("scalar_fn_e.parquet"), footers)
    var out = List[CodecRefusal]()
    for i in range(len(cases)):
        var message = String("")
        try:
            message = codec_message(plan_from_sql(cases[i].sql, catalog, ParquetFooters()))
        except:
            # The text does not parse or bind: not the codec's refusal.
            continue
        if message.byte_length() > 0:
            out.append(CodecRefusal(cases[i].name, refusal_token(message), message))
    return out^


def new_context() raises -> EngineContext:
    """A context with the corpus's tables T and E registered as `t` and
    `e`."""
    var ctx = EngineContext(EngineOptions(worker_count=2))
    register_parquet(ctx, "t", data_path("scalar_fn_t.parquet"))
    register_parquet(ctx, "e", data_path("scalar_fn_e.parquet"))
    return ctx^


def engine_outcome(mut ctx: EngineContext, staged: StagedCase) -> String:
    """How `staged` ends through `run_sql`: `equal`, `equal_within_4_ulps`,
    `differs`, `unreadable`, `batches_<n>` (not one result batch) or
    `refused_<step>`."""
    var out = run_sql(ctx, staged.sql)
    if out.refusal:
        return String("refused_") + out.refusal.value().step
    if len(out.batches) != 1:
        return String("batches_") + String(len(out.batches))
    return answer_outcome(out.batches[0], staged.tsv, staged.ordered)
