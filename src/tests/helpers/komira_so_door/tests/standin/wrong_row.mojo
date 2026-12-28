# FFI-BOUNDARY: a stand-in libkomira for komira_so_door's test_standins, which
# opens it with SoDoor.open_at and calls it as it calls libkomira. The caller
# owns every pointer passed in; this library writes only the length slot of the
# error calls, the two slots of the progress call and, on a plan, the caller's ArrowArrayStream, and keeps none of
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
plan under one, cancelled or not, answers the same rows, and its progress is 0
of 0 segments. It reports ABI version 1.16, whatever
libkomira's is; the test expects that number of it.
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
    return 1016


@export
def komira_ctx_new_with_options(workers: Int64, budget: Int64) abi("C") -> Int:
    return Int(workers) + 1


@export
def komira_ctx_free(ctx: Int) abi("C"):
    pass


@export
def komira_last_error(
    # SAFETY: `out_len` is the caller's one UInt64 slot, alive for this call
    # and written once; no pointer is kept.
    ctx: Int, buf: Int, cap: UInt64, out_len: UnsafePointer[UInt64, MutUntrackedOrigin]
) abi("C") -> Int32:
    out_len[] = 0
    return 0


@export
def komira_last_error_code(
    # SAFETY: as komira_last_error, which this forwards to.
    ctx: Int, buf: Int, cap: UInt64, out_len: UnsafePointer[UInt64, MutUntrackedOrigin]
) abi("C") -> Int32:
    return komira_last_error(ctx, buf, cap, out_len)


@export
def komira_last_error_step(ctx: Int) abi("C") -> Int32:
    return 0


@export
def komira_plan_stream(
    # SAFETY: `out_stream` is the caller's ArrowArrayStream, writable for this
    # call; build_record_batch_stream fills it whole and keeps no pointer to it.
    ctx: Int, plan: Int, plan_len: UInt64, out_stream: UnsafePointer[CArrowArrayStream, MutUntrackedOrigin]
) abi("C") -> Int32:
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
