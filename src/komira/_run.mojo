"""A LazyFrame's run: the scan's source read from the library, the plan built
over it, and the plan run, to answer its rows or to write them to a file.

A scan reads one of three formats, each through its own call of the library:
Parquet (komira_parquet_source, a WireParquetSource), CSV (komira_csv_binding)
and newline-delimited JSON (komira_json_binding), both a WireScanBinding with
the column types the library infers. The library reads the source when the
frame is run, not when it is made.

A write runs the plan with a write target: the library writes the file and
answers one row of one column, `Count`, the number of rows written.

On a library of ABI 1.12 or later both run the plan under a run handle
(`_lib.run_plan`), so a Ctrl-C cancels it, and `run_frame_reporting` gives its
progress to a `Progress`.
"""

from komira_error import KomiraError, RESULT_NOT_READ, Stage
from plan_proto.plan import WireParquetSource, WireScanBinding, WireWriteTarget
from proto_codec import decode_proto

from ._lib import Library, csv_binding, json_binding, parquet_source, run_plan, run_plan_reporting
from ._build import build_on
from ._plan import Node, Verb, encode, scan, scan_binding
from .progress import Progress
from .result import Result

# A scan's format.
comptime PARQUET = 0
comptime CSV = 1
comptime NDJSON = 2


@fieldwise_init
struct Scan(Copyable, Movable):
    """What a LazyFrame reads: the location, as the library is given it, its
    format, and for CSV the separator byte and whether the first line is a
    header."""

    var location: String
    var format: Int
    var separator: UInt8
    var has_header: Bool


def parquet_scan(var location: String) -> Scan:
    return Scan(location^, PARQUET, 0, False)


def _scan_node(lib: Library, ctx: Int, scan_of: Scan) raises KomiraError -> Node:
    """The scan of `scan_of`, its source read from the library in `ctx`."""
    if scan_of.format == PARQUET:
        var bytes = parquet_source(lib, ctx, scan_of.location)
        var src: WireParquetSource
        try:
            src = decode_proto[WireParquetSource](bytes^)
        except e:
            raise KomiraError(
                Stage.BIND,
                String("komira_parquet_source answered bytes that are not a WireParquetSource: ") + String(e),
                code=String(RESULT_NOT_READ),
            )
        return scan(src^)
    var op: String
    var bytes: List[UInt8]
    if scan_of.format == CSV:
        op = "komira_csv_binding"
        bytes = csv_binding(lib, ctx, scan_of.location, scan_of.separator, scan_of.has_header)
    else:
        op = "komira_json_binding"
        bytes = json_binding(lib, ctx, scan_of.location)
    var binding: WireScanBinding
    try:
        binding = decode_proto[WireScanBinding](bytes^)
    except e:
        raise KomiraError(
            Stage.BIND,
            op + " answered bytes that are not a WireScanBinding: " + String(e),
            code=String(RESULT_NOT_READ),
        )
    return scan_binding(binding^)


def _plan_bytes(lib: Library, ctx: Int, scan_of: Scan, verbs: List[Verb], var target: Optional[WireWriteTarget]) raises KomiraError -> List[UInt8]:
    var node = build_on(_scan_node(lib, ctx, scan_of), verbs)
    try:
        return encode(node^, target^)
    except e:
        raise KomiraError(Stage.SETUP, String("the plan could not be encoded: ") + String(e))


def run_frame(lib: Library, ctx: Int, scan_of: Scan, verbs: List[Verb]) raises KomiraError -> Result:
    """The Result of `verbs` over the source `scan_of`, in `ctx`."""
    return Result(run_plan(lib, ctx, _plan_bytes(lib, ctx, scan_of, verbs, None)))


def run_frame_reporting[P: Progress](
    lib: Library, ctx: Int, scan_of: Scan, verbs: List[Verb], mut progress: P
) raises KomiraError -> Result:
    """`run_frame`, with the run's progress given to `progress`."""
    return Result(run_plan_reporting(lib, ctx, _plan_bytes(lib, ctx, scan_of, verbs, None), progress))


def check_written(result: Result) raises KomiraError:
    """Checks the answer of a write: the one row of the one column `Count`
    (the number of rows written) that the library answers a plan with a write
    target. Any other answer is RESULT_NOT_READ at stage RUNTIME."""
    var names = result.column_names()
    if len(names) != 1 or names[0] != "Count" or result.num_rows() != 1:
        raise KomiraError(
            Stage.RUNTIME,
            String("the library answered a write with ") + String(result.num_rows()) + " rows of the columns ("
            + ", ".join(names) + "), not one row of Count",
            code=String(RESULT_NOT_READ),
        )


def write_frame(lib: Library, ctx: Int, scan_of: Scan, verbs: List[Verb], var target: WireWriteTarget) raises KomiraError:
    """Runs `verbs` over the source `scan_of` in `ctx` and writes their rows
    to `target`; returns once the file is complete."""
    var plan = _plan_bytes(lib, ctx, scan_of, verbs, Optional[WireWriteTarget](target^))
    check_written(Result(run_plan(lib, ctx, plan)))
