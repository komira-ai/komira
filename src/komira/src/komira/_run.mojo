"""A LazyFrame's run: the scan's source read from the library, the plan built
over it, and the plan run, to answer its rows or to write them to a file.

A scan reads one of three formats, each through its own call of the library:
Parquet (komira_parquet_source, a WireParquetSource; or, over a `files` value,
komira_bound_source after the credential is sealed and the source bound on the
session as `#frame-source-<n>`), CSV (komira_csv_binding)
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

from ._lib import (
    Library,
    bind_source,
    bound_source,
    check_files_abi,
    credential_add,
    credential_seal,
    credential_set,
    csv_binding,
    json_binding,
    parquet_source,
    run_plan,
    run_plan_reporting,
)
from ._build import build_on
from ._plan import Node, Verb, encode, scan, scan_binding
from .credentials import Credential
from .files import Files
from .progress import Progress
from .result import Result

# A scan's format.
comptime PARQUET = 0
comptime CSV = 1
comptime NDJSON = 2


struct Scan(Copyable, Movable):
    """What a LazyFrame reads: the location, as the library is given it, its
    format, and for CSV the separator byte and whether the first line is a
    header."""

    var location: String
    var format: Int
    var separator: UInt8
    var has_header: Bool
    # A Parquet scan over a `files` value: its location is bound on the
    # session when the frame is run, with its credential sealed there.
    var source: Optional[Files]

    def __init__(
        out self, var location: String, format: Int, separator: UInt8, has_header: Bool, var source: Optional[Files] = None
    ):
        self.location = location^
        self.format = format
        self.separator = separator
        self.has_header = has_header
        self.source = source^


def parquet_scan(var location: String) -> Scan:
    return Scan(location^, PARQUET, 0, False)


def files_scan(var source: Files) -> Scan:
    """A Parquet scan over `source`, bound when the frame is run."""
    return Scan(source.location(), PARQUET, 0, False, Optional[Files](source^))


def _seal(lib: Library, ctx: Int, credential: Credential) raises KomiraError:
    """Makes `credential` the session's value of its name: komira_credential_add,
    then _set for each field in turn, then _seal. A built-in credential has no
    definition, so nothing is called for it."""
    if credential._is_built_in():
        return
    var id = credential_add(lib, ctx, credential._kind, credential._name)
    for f in credential._fields:
        credential_set(lib, ctx, id, f.field, f.value)
    credential_seal(lib, ctx, id)


def _bound_bytes(lib: Library, ctx: Int, source: Files, name: String) raises KomiraError -> List[UInt8]:
    """The WireParquetSource bytes of `source` bound on the session as `name`:
    the library's ABI is checked first, so that nothing is sealed or bound on
    one too old; then the credential is sealed, the source bound, and the
    bound table's source asked for."""
    check_files_abi(lib)
    _seal(lib, ctx, source._credential)
    bind_source(lib, ctx, name, source._wire())
    return bound_source(lib, ctx, name)


def _parquet_node(op: String, var bytes: List[UInt8]) raises KomiraError -> Node:
    var src: WireParquetSource
    try:
        src = decode_proto[WireParquetSource](bytes^)
    except e:
        raise KomiraError(
            Stage.BIND,
            op + " answered bytes that are not a WireParquetSource: " + String(e),
            code=String(RESULT_NOT_READ),
        )
    return scan(src^)


def _scan_node(lib: Library, ctx: Int, scan_of: Scan, source_name: String) raises KomiraError -> Node:
    """The scan of `scan_of`, its source read from the library in `ctx`; a
    `files` source is bound there as `source_name`."""
    if scan_of.format == PARQUET:
        if scan_of.source:
            return _parquet_node("komira_bound_source", _bound_bytes(lib, ctx, scan_of.source.value(), source_name))
        return _parquet_node("komira_parquet_source", parquet_source(lib, ctx, scan_of.location))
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


def _plan_bytes(
    lib: Library,
    ctx: Int,
    scan_of: Scan,
    verbs: List[Verb],
    var target: Optional[WireWriteTarget],
    source_name: String = "#frame-source-1",
) raises KomiraError -> List[UInt8]:
    var node = build_on(_scan_node(lib, ctx, scan_of, source_name), verbs)
    try:
        return encode(node^, target^)
    except e:
        raise KomiraError(Stage.SETUP, String("the plan could not be encoded: ") + String(e))


def run_frame(
    lib: Library, ctx: Int, scan_of: Scan, verbs: List[Verb], source_name: String = "#frame-source-1"
) raises KomiraError -> Result:
    """The Result of `verbs` over the source `scan_of`, in `ctx`; a `files`
    source is bound there as `source_name`."""
    return Result(run_plan(lib, ctx, _plan_bytes(lib, ctx, scan_of, verbs, None, source_name)))


def run_frame_reporting[P: Progress](
    lib: Library, ctx: Int, scan_of: Scan, verbs: List[Verb], mut progress: P, source_name: String = "#frame-source-1"
) raises KomiraError -> Result:
    """`run_frame`, with the run's progress given to `progress`."""
    return Result(run_plan_reporting(lib, ctx, _plan_bytes(lib, ctx, scan_of, verbs, None, source_name), progress))


def frame_plan(
    lib: Library, ctx: Int, scan_of: Scan, verbs: List[Verb], source_name: String
) raises KomiraError -> List[UInt8]:
    """The plan bytes of `verbs` over the source `scan_of`, in `ctx`, for a
    query handle to run; a `files` source is bound there as `source_name`."""
    return _plan_bytes(lib, ctx, scan_of, verbs, None, source_name)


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


def write_frame(
    lib: Library, ctx: Int, scan_of: Scan, verbs: List[Verb], var target: WireWriteTarget, source_name: String = "#frame-source-1"
) raises KomiraError:
    """Runs `verbs` over the source `scan_of` in `ctx` and writes their rows
    to `target`; returns once the file is complete."""
    var plan = _plan_bytes(lib, ctx, scan_of, verbs, Optional[WireWriteTarget](target^), source_name)
    check_written(Result(run_plan(lib, ctx, plan)))
