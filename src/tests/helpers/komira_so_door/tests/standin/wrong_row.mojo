# FFI-BOUNDARY: a stand-in libkomira for the tests of komira_so_door, which
# open it with SoDoor.open_at and call it as they call libkomira. The caller
# owns every pointer passed in; this library writes only the length slot of the
# error and path calls, the byte buffer of either up to the capacity given with
# it, the two slots of the progress call and, on a plan, the caller's
# ArrowArrayStream, and keeps none of
# them. What the stream holds is this library's until the stream's release
# callback, which the caller calls once, frees it (arrow_ipc's
# build_record_batch_stream). The context and the run handle are words, not
# pointers, so nothing is freed with them. tests/pointer_lint_ffi.tsv names this file.
"""A stand-in libkomira that answers every plan with the answer of
trips_by_fare.txtpb (tests/fixtures), one cell changed: Bergen's fare is 7.5
where trips.csv has 7.75. Its every call succeeds, so only a comparison of the
rows can tell it from libkomira. Two worker counts make the stream of that
answer fail instead, after komira_plan_stream returned success: 1 when its
schema is read, 2 when its rows are. A run handle is accepted and ignored: a
plan under one, cancelled or not, is answered as without it, and its progress
is 0 of 0 segments.

It describes every path, whatever is there, with the same bytes: a
WireParquetSource of the one path `wrong.parquet`, so no binding, schema or
file list it gives is that of the path asked. Two worker counts break the
second call of that protocol: 3 fails it, 4 reports another length than the
first call did.

A context of 5 workers refuses every plan and every path instead, as
libkomira refuses (status -3, an error that reads whole), at step bind with the
code `WRONG_REFUSAL` and a message that is that of no refusal of libkomira.

It reports ABI version 2.0, the major of the library it stands in for, so a
loader that holds a 2.x floor opens it; a test passes that number to the
door.
"""

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatchBuilder
from arrow.schema import Field, RecordBatch, Schema, SchemaBuilder
from arrow.string_array import StringArray
from arrow_ipc.c_data_stream import CArrowArrayStream, build_record_batch_stream
from containers.slab import Slab


comptime _SCHEMA_FAILS = 2
"""The context of 1 worker."""
comptime _ROWS_FAIL = 3
"""The context of 2 workers."""
comptime _FILL_FAILS = 4
"""The context of 3 workers."""
comptime _FILL_GROWS = 5
"""The context of 4 workers."""
comptime _REFUSES = 6
"""The context of 5 workers."""
comptime _WRONG_PATH: StaticString = "wrong.parquet"


def _schema() -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, nullable=True))
    sb.add_field(Field("city", ArrowType.STRING, nullable=True))
    sb.add_field(Field("fare", ArrowType.FLOAT64, nullable=True))
    return sb.build()


def _answer() raises -> RecordBatch:
    var fares = PrimitiveArray[DType.float64].allocate_nullable(4)
    fares.set(0, 30.25)
    fares.set(1, 12.5)
    fares.set(2, 7.5)
    fares._set_null(3)
    var rbb = RecordBatchBuilder.with_capacity(3)
    rbb.add_column(Column.from_primitive[DType.int64](PrimitiveArray[DType.int64].from_list([2, 1, 4, 3])))
    rbb.add_column(
        Column.from_string(
            StringArray.from_strings_with_validity(
                [String("Paris"), String("Lyon"), String("Bergen"), String("Oslo")], [True, True, True, True]
            )
        )
    )
    rbb.add_column(Column.from_primitive[DType.float64](fares^))
    return rbb.build(_schema())


@export
def komira_abi_version() abi("C") -> Int32:
    return 2000


@export
def komira_ctx_new_with_options(workers: Int64, budget: Int64) abi("C") -> Int:
    return Int(workers) + 1


@export
def komira_ctx_free(ctx: Int) abi("C"):
    pass


def _error_text(
    # SAFETY: `buf` is the caller's buffer of `cap` bytes (NULL when `cap` is
    # 0) and `out_len` its one UInt64 slot, both alive for the export's call;
    # `buf` is written only when `cap` holds all the text. None is kept.
    ctx: Int, text: StaticString, buf: UnsafePointer[UInt8, MutUntrackedOrigin], cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) -> Int32:
    """The text by the two-call protocol; none unless the context refuses."""
    if ctx != _REFUSES:
        out_len[] = 0
        return 0
    var bytes = text.as_bytes()
    out_len[] = UInt64(len(bytes))
    if cap < UInt64(len(bytes)):
        return -4
    for i in range(len(bytes)):
        buf[i] = bytes[i]
    return 0


@export
def komira_last_error(
    # SAFETY: as _error_text, which this forwards to.
    ctx: Int, buf: UnsafePointer[UInt8, MutUntrackedOrigin], cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    return _error_text(ctx, "WRONG_REFUSAL: everything is refused", buf, cap, out_len)


@export
def komira_last_error_code(
    # SAFETY: as _error_text, which this forwards to.
    ctx: Int, buf: UnsafePointer[UInt8, MutUntrackedOrigin], cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    return _error_text(ctx, "WRONG_REFUSAL", buf, cap, out_len)


@export
def komira_last_error_step(ctx: Int) abi("C") -> Int32:
    return 2 if ctx == _REFUSES else 0


def _describe(
    # SAFETY: `buf` is the caller's buffer of `cap` bytes (NULL when `cap` is
    # 0) and `out_len` its one UInt64 slot, both alive for the export's call;
    # `buf` is written only when `cap` holds all the bytes. None is kept.
    ctx: Int, buf: UnsafePointer[UInt8, MutUntrackedOrigin], cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) -> Int32:
    if ctx == _REFUSES:
        return -3
    var path = _WRONG_PATH.as_bytes()
    # Field 1, length-delimited: WireParquetSource.paths.
    var bytes: List[UInt8] = [0x0A, UInt8(len(path))]
    bytes.extend(path)
    out_len[] = UInt64(len(bytes))
    if cap < UInt64(len(bytes)):
        return -4
    if ctx == _FILL_FAILS:
        return -2
    if ctx == _FILL_GROWS:
        out_len[] += 1
    for i in range(len(bytes)):
        buf[i] = bytes[i]
    return 0


@export
def komira_arrow_binding(
    # SAFETY: as _describe, which this forwards to.
    ctx: Int, path: Int, buf: UnsafePointer[UInt8, MutUntrackedOrigin], cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    return _describe(ctx, buf, cap, out_len)


@export
def komira_orc_binding(
    # SAFETY: as _describe, which this forwards to.
    ctx: Int, path: Int, buf: UnsafePointer[UInt8, MutUntrackedOrigin], cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    return _describe(ctx, buf, cap, out_len)


@export
def komira_parquet_schema(
    # SAFETY: as _describe, which this forwards to.
    ctx: Int, path: Int, buf: UnsafePointer[UInt8, MutUntrackedOrigin], cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    return _describe(ctx, buf, cap, out_len)


@export
def komira_parquet_source(
    # SAFETY: as _describe, which this forwards to.
    ctx: Int, path: Int, mode: Int32, buf: UnsafePointer[UInt8, MutUntrackedOrigin], cap: UInt64,
    out_len: UnsafePointer[UInt64, MutUntrackedOrigin],
) abi("C") -> Int32:
    return _describe(ctx, buf, cap, out_len)


@export
def komira_plan_stream(
    # SAFETY: `out_stream` is the caller's ArrowArrayStream, writable for this
    # call; build_record_batch_stream fills it whole and keeps no pointer to it.
    ctx: Int, plan: Int, plan_len: UInt64, out_stream: UnsafePointer[CArrowArrayStream, MutUntrackedOrigin]
) abi("C") -> Int32:
    if ctx == _REFUSES:
        return -3
    try:
        var batches = Slab[RecordBatch].with_capacity(1)
        batches.append(_answer())
        build_record_batch_stream(batches^, _schema(), out_stream)
        # A stream with no producer behind it answers each read with EINVAL.
        var failing = CArrowArrayStream()
        if ctx == _SCHEMA_FAILS:
            out_stream[].get_schema = failing.get_schema
        if ctx == _ROWS_FAIL:
            out_stream[].get_next = failing.get_next
        return 0
    except:
        return -3


@export
def komira_plan_stream_run(
    # SAFETY: as komira_plan_stream, which this forwards to.
    ctx: Int, plan: Int, plan_len: UInt64, run: Int, out_stream: UnsafePointer[CArrowArrayStream, MutUntrackedOrigin]
) abi("C") -> Int32:
    return komira_plan_stream(ctx, plan, plan_len, out_stream)


@export
def komira_run_new() abi("C") -> Int:
    return 1


@export
def komira_run_free(run: Int) abi("C"):
    pass


@export
def komira_run_cancel(run: Int) abi("C") -> Int32:
    return 0


@export
def komira_run_progress(
    # SAFETY: `done` and `total` are the caller's one UInt64 slot each, alive for
    # this call and written once; no pointer is kept.
    run: Int, done: UnsafePointer[UInt64, MutUntrackedOrigin], total: UnsafePointer[UInt64, MutUntrackedOrigin]
) abi("C") -> Int32:
    done[] = 0
    total[] = 0
    return 0
