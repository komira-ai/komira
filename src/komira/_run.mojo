"""A LazyFrame's run: the scan's source read from the library, the plan built
over it, and the plan run."""

from komira_error import KomiraError, RESULT_NOT_READ, Stage
from plan_proto.plan import WireParquetSource
from proto_codec import decode_proto

from ._lib import Library, parquet_source, run_plan
from ._plan import Verb, build, encode
from .result import Result


def run_frame(lib: Library, ctx: Int, source: String, verbs: List[Verb]) raises KomiraError -> Result:
    """The Result of `verbs` over the Parquet files at `source`, in `ctx`."""
    var bytes = parquet_source(lib, ctx, source)
    var src: WireParquetSource
    try:
        src = decode_proto[WireParquetSource](bytes^)
    except e:
        raise KomiraError(
            Stage.BIND,
            String("komira_parquet_source answered bytes that are not a WireParquetSource: ") + String(e),
            code=String(RESULT_NOT_READ),
        )
    var node = build(src^, verbs)
    var plan: List[UInt8]
    try:
        plan = encode(node^)
    except e:
        raise KomiraError(Stage.SETUP, String("the plan could not be encoded: ") + String(e))
    return Result(run_plan(lib, ctx, plan))
