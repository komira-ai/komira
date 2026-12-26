# =============================================================================
# SOURCE_ARROW_IPC: one local Arrow IPC file read at the spec's schema
# =============================================================================
#
# Each file is written here in the test's scratch directory with the arrow_ipc
# encoders (the File grammar: magic, schema, dictionary and record batches,
# footer), and the source the spec builds is drained by workers claiming in
# turn, the way the driver's workers do. The main file holds, for row g,
# `id = g` (never NULL), `v = g * 0.5` (NULL when g % 4 == 0) and `s = "s<g>"`
# (NULL when g % 5 == 3), in that column order. What these tests prove:
#
#   * test_the_spec_columns_come_back_in_the_spec_order_not_the_files: a spec of
#     [s, id] over a file of [id, v, s] gives two columns in that order at the
#     spec's types, v is not read, and morsels of three rows give every row
#     once.
#   * test_nulls_are_kept_and_values_are_exact: a spec of [v, s, id] keeps every
#     NULL of v and s and every other value.
#   * test_several_record_batches_give_every_row_once: a file of four record
#     batches (5, 1, 9 and 4 rows) is served by one cursor: every id comes back
#     once, in file order, with its v and s.
#   * test_an_lz4_body_is_read and test_a_zstd_body_is_read: a file whose
#     batches carry an LZ4_FRAME (a ZSTD) body reads the same rows.
#   * test_a_dictionary_string_column_is_read_as_strings: a dictionary-encoded
#     string column, with a NULL, is a STRING column of the expanded values.
#   * test_a_timestamp_keeps_its_unit_and_timezone: a TIMESTAMP_NS column with
#     the timezone UTC, a naive TIMESTAMP_MS column and a DATE32 column keep
#     their type, their timezone and their values.
#   * test_a_large_string_column_is_refused_by_name: a spec that names a
#     LARGE_STRING column is refused before the file is read (the engine's cut
#     into morsels has no arm for it), and a spec that leaves it out reads the
#     file's other columns.
#   * test_a_large_string_column_bound_as_string_is_narrowed: a file's
#     LARGE_STRING column, with a NULL, read under a column bound as STRING
#     (how the bind serves it) gives every value and the NULL, as STRING.
#   * test_an_empty_file_is_no_row_at_the_schema: a file of no record batch
#     serves no morsel, and the source's schema is still the spec's.
#   * test_a_spec_of_no_column_counts_the_rows: a spec of no column (what a
#     count(*) reads) gives the rows of every batch, and a file of no row none.
#   * test_a_column_bound_at_another_type_is_refused,
#     test_a_column_bound_at_another_timezone_is_refused,
#     test_a_column_the_file_lacks_is_refused,
#     test_a_missing_file_is_refused_naming_it,
#     test_an_arrow_ipc_stream_is_refused_naming_the_file and
#     test_a_spec_with_no_path_is_refused: each is an error whose text names the
#     file (and the column), never a batch with a column missing or retyped.
#   * test_a_plan_over_an_arrow_ipc_file_runs_end_to_end: RealBuilder builds the
#     SOURCE_ARROW_IPC member of a segment, and run_plan gives the rows a filter
#     keeps, projected, in file order, on one worker and on three.
# =============================================================================

from std.testing import (
    TestSuite,
    assert_equal,
    assert_false,
    assert_raises,
    assert_true,
)

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.dictionary_array import StringDictionaryArray
from arrow.large_string_array import LargeStringArray
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, Schema, SchemaBuilder
from arrow.string_array import StringArray
from arrow_ipc.ipc_body_compression import (
    encode_record_batch_message_compressed,
)
from arrow_ipc.ipc_encoder_dispatch import (
    arrow_ipc_eos_bytes,
    arrow_ipc_file_magic_header,
    arrow_ipc_message_metadata_length,
    encode_dictionary_batch_message_from_string_column,
    encode_footer_message,
    encode_record_batch_message,
    encode_schema_message,
)
from arrow_ipc.ipc_flatbuf import Block
from async_api.token import CancellationToken
from byte_buffer.heap_region import HeapRegion
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer
from compression.compression_codecs import Lz4Frame, Zstd
from containers.slab import Slab
from morsel.morsel import Morsel
from morsel.morsel_source import MorselSourceImpl
from parquet.runtime_footer_cache import ParquetMetadataCache
from physical_plan.physical_plan import (
    KEY_DTYPE_NONE,
    MorselOp,
    ORDER_NONE,
    SegmentDescPod,
    SINK_COLLECT,
    SINK_ORIENT_COLUMNAR,
    SOURCE_ARROW_IPC,
    SourceSpecPod,
)
from pipeline_exec.fake_dispatch import InlineDispatch
from pipeline_exec.plan_harness import (
    chain,
    column_names,
    int64_column,
    null_column,
    project_columns,
    string_column,
)
from pipeline_exec.real_builder import RealBuilder
from pipeline_exec.run_plan import run_plan
from pipeline_exec.source_arrow_ipc import build_arrow_ipc_source
from plan_expr.expr import BIN_GE, Expr
from plan_expr.expr_pool import ExprPool
from plan_expr.scalar_value import ScalarValue
from runtime_paths import test_tmpdir

comptime NW = 3
comptime _PLAIN = 0
comptime _LZ4 = 1
comptime _ZSTD = 2


# ---- writing files -----------------------------------------------------------


def _append(mut out: List[UInt8], b: SharedAlignedBuffer[HeapRegion]):
    for i in range(b.len()):
        out.append(b.read_u8_at(i))


def _block_for(offset: Int, frame: SharedAlignedBuffer[HeapRegion]) raises -> Block:
    var meta = Int(arrow_ipc_message_metadata_length(frame))
    return Block(
        offset=Int64(offset),
        meta_data_length=Int32(meta),
        body_length=Int64(frame.len() - meta),
    )


def _frame(
    var cols: Slab[Column[HeapRegion]], codec: Int
) raises -> SharedAlignedBuffer[HeapRegion]:
    if codec == _LZ4:
        return encode_record_batch_message_compressed[Lz4Frame](cols^)
    if codec == _ZSTD:
        return encode_record_batch_message_compressed[Zstd[3]](cols^)
    return encode_record_batch_message(cols^)


def _store(path: String, bytes: List[UInt8]) raises:
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()


struct _FileBytes(Movable):
    """An Arrow IPC File under construction: magic, schema, any dictionary
    batch, then one record batch per `add`."""

    var schema: Schema
    var bytes: List[UInt8]
    var dict_blocks: List[Block]
    var blocks: List[Block]

    def __init__(out self, var schema: Schema) raises:
        self.bytes = List[UInt8]()
        _append(self.bytes, arrow_ipc_file_magic_header())
        _append(self.bytes, encode_schema_message(schema))
        self.schema = schema^
        self.dict_blocks = List[Block]()
        self.blocks = List[Block]()

    def dictionary(mut self, dict_id: Int, values: List[String]) raises:
        var frame = encode_dictionary_batch_message_from_string_column(
            Int64(dict_id),
            Column.from_string(StringArray.from_strings(values)),
            is_delta=False,
        )
        self.dict_blocks.append(_block_for(len(self.bytes), frame))
        _append(self.bytes, frame)

    def add(mut self, var cols: Slab[Column[HeapRegion]], codec: Int) raises:
        var frame = _frame(cols^, codec)
        self.blocks.append(_block_for(len(self.bytes), frame))
        _append(self.bytes, frame)

    def write(mut self, name: String) raises -> String:
        _append(self.bytes, arrow_ipc_eos_bytes())
        _append(
            self.bytes,
            encode_footer_message(
                self.schema, self.dict_blocks.copy(), self.blocks.copy()
            ),
        )
        var path = test_tmpdir() + "/" + name
        _store(path, self.bytes)
        return path^


# ---- the main file: id, v, s -------------------------------------------------


def _v_is_null(g: Int) -> Bool:
    return g % 4 == 0


def _s_is_null(g: Int) -> Bool:
    return g % 5 == 3


def _main_file_schema() -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(Field("v", ArrowType.FLOAT64, True))
    sb.add_field(Field("s", ArrowType.STRING, True))
    return sb.build()


def _main_cols(base: Int, n: Int) raises -> Slab[Column[HeapRegion]]:
    var ids = PrimitiveArray[DType.int64].allocate(n)
    var v = PrimitiveArray[DType.float64].allocate_nullable(n)
    var s_vals = List[String]()
    var s_valid = List[Bool]()
    for i in range(n):
        var g = base + i
        ids.set(i, Int64(g))
        if _v_is_null(g):
            v._set_null(i)
        else:
            v.set(i, Float64(g) * 0.5)
        s_valid.append(not _s_is_null(g))
        s_vals.append(String("") if _s_is_null(g) else "s" + String(g))
    var cols = Slab[Column[HeapRegion]]()
    cols.append(Column.from_primitive[DType.int64](ids^))
    cols.append(Column.from_primitive[DType.float64](v^))
    cols.append(
        Column.from_string(
            StringArray.from_strings_with_validity(s_vals, s_valid)
        )
    )
    return cols^


def _main_file(
    name: String, sizes: List[Int], codec: Int = _PLAIN
) raises -> String:
    var file = _FileBytes(_main_file_schema())
    var base = 0
    for k in range(len(sizes)):
        file.add(_main_cols(base, sizes[k]), codec)
        base += sizes[k]
    return file.write(name)


def _total(sizes: List[Int]) -> Int:
    var n = 0
    for i in range(len(sizes)):
        n += sizes[i]
    return n


# ---- specs and draining ------------------------------------------------------


def _spec_schema(
    a: String, ta: ArrowType, b: String = "", tb: ArrowType = ArrowType.NULL,
    c: String = "", tc: ArrowType = ArrowType.NULL,
) -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field(a, ta, True))
    if b.byte_length() > 0:
        sb.add_field(Field(b, tb, True))
    if c.byte_length() > 0:
        sb.add_field(Field(c, tc, True))
    return sb.build()


def _source(
    path: String, var schema: Schema, morsel_rows: Int = 3
) raises -> Slab[Morsel]:
    var spec = SourceSpecPod.arrow_ipc(String(path), schema^)
    return _drain(build_arrow_ipc_source(spec, morsel_rows))


def _drain[S: MorselSourceImpl](src: S) raises -> Slab[Morsel]:
    """Every morsel, the workers claiming in turn until each has been told
    the input ended."""
    var out = Slab[Morsel]()
    var live = List[Bool](length=NW, fill=True)
    var n_live = NW
    while n_live > 0:
        for w in range(NW):
            if not live[w]:
                continue
            var m = src.next_morsel(w)
            if m:
                out.append(m.take())
            else:
                live[w] = False
                n_live -= 1
    return out^


def _in_position_order(ref morsels: Slab[Morsel]) -> List[Int]:
    """Indices of `morsels` sorted by (partition id, origin hint)."""
    var order = List[Int]()
    for i in range(len(morsels)):
        order.append(i)
    for i in range(1, len(order)):
        var j = i
        while j > 0:
            ref p = morsels[order[j - 1]]
            ref q = morsels[order[j]]
            var after = p.partition_id > q.partition_id or (
                p.partition_id == q.partition_id
                and p.origin_hint > q.origin_hint
            )
            if not after:
                break
            var t = order[j - 1]
            order[j - 1] = order[j]
            order[j] = t
            j -= 1
    return order^


def _ints(ref morsels: Slab[Morsel], col: Int) raises -> List[Int]:
    var out = List[Int]()
    var order = _in_position_order(morsels)
    for k in range(len(order)):
        var values = int64_column(morsels[order[k]].batch, col)
        for i in range(len(values)):
            out.append(values[i])
    return out^


def _strings(ref morsels: Slab[Morsel], col: Int) raises -> List[String]:
    var out = List[String]()
    var order = _in_position_order(morsels)
    for k in range(len(order)):
        var values = string_column(morsels[order[k]].batch, col)
        for i in range(len(values)):
            out.append(values[i])
    return out^


def _floats(ref morsels: Slab[Morsel], col: Int) raises -> List[Float64]:
    var out = List[Float64]()
    var order = _in_position_order(morsels)
    for k in range(len(order)):
        ref batch = morsels[order[k]].batch
        var values = batch.column_at(col).as_primitive[DType.float64]()
        for i in range(batch.num_rows()):
            out.append(values.get(i))
    return out^


def _nulls(ref morsels: Slab[Morsel], col: Int) -> List[Bool]:
    var out = List[Bool]()
    var order = _in_position_order(morsels)
    for k in range(len(order)):
        var values = null_column(morsels[order[k]].batch, col)
        for i in range(len(values)):
            out.append(values[i])
    return out^


def _rows(ref morsels: Slab[Morsel]) -> Int:
    var n = 0
    for i in range(len(morsels)):
        n += morsels[i].batch.num_rows()
    return n


def _refusal(path: String, var schema: Schema) -> String:
    """The text of the error building the source raises, or an empty string."""
    try:
        _ = _source(path, schema^)
    except e:
        return String(e)
    return String("")


def _cannot_be_read(path: String) -> String:
    return "pipeline_exec: the Arrow IPC file '" + path + "' cannot be read: "


def _check_main_rows(
    ref morsels: Slab[Morsel], total: Int, id_col: Int, v_col: Int, s_col: Int
) raises:
    """Every row g of the main file, once and in file order, in the columns
    given (a column of -1 is not checked)."""
    assert_equal(_rows(morsels), total)
    if id_col >= 0:
        var ids = _ints(morsels, id_col)
        assert_equal(len(ids), total)
        for g in range(total):
            assert_equal(ids[g], g, "id of row " + String(g))
    if v_col >= 0:
        var v = _floats(morsels, v_col)
        var v_null = _nulls(morsels, v_col)
        for g in range(total):
            assert_equal(v_null[g], _v_is_null(g), "v null of row " + String(g))
            if not _v_is_null(g):
                assert_equal(v[g], Float64(g) * 0.5, "v of row " + String(g))
    if s_col >= 0:
        var s = _strings(morsels, s_col)
        var s_null = _nulls(morsels, s_col)
        for g in range(total):
            assert_equal(s_null[g], _s_is_null(g), "s null of row " + String(g))
            if not _s_is_null(g):
                assert_equal(s[g], "s" + String(g), "s of row " + String(g))


# ---- rows, order and types ---------------------------------------------------


def test_the_spec_columns_come_back_in_the_spec_order_not_the_files() raises:
    var sizes = List[Int]()
    sizes.append(10)
    var path = _main_file("order.arrow", sizes)
    var morsels = _source(
        path, _spec_schema("s", ArrowType.STRING, "id", ArrowType.INT64), 3
    )
    assert_true(len(morsels) >= 4)
    for m in range(len(morsels)):
        var names = column_names(morsels[m].batch)
        assert_equal(len(names), 2)
        assert_equal(names[0], "s")
        assert_equal(names[1], "id")
        assert_true(morsels[m].batch.schema.field_arrow_type(0) == ArrowType.STRING)
        assert_true(morsels[m].batch.schema.field_arrow_type(1) == ArrowType.INT64)
    _check_main_rows(morsels, 10, 1, -1, 0)


def test_nulls_are_kept_and_values_are_exact() raises:
    var sizes = List[Int]()
    sizes.append(20)
    var path = _main_file("nulls.arrow", sizes)
    var morsels = _source(
        path,
        _spec_schema(
            "v", ArrowType.FLOAT64, "s", ArrowType.STRING, "id", ArrowType.INT64
        ),
        4,
    )
    _check_main_rows(morsels, 20, 2, 0, 1)
    var v_null = _nulls(morsels, 0)
    var any_null = False
    var any_valid = False
    for g in range(20):
        any_null = any_null or v_null[g]
        any_valid = any_valid or not v_null[g]
    assert_true(any_null and any_valid)


def test_several_record_batches_give_every_row_once() raises:
    var sizes = List[Int]()
    sizes.append(5)
    sizes.append(1)
    sizes.append(9)
    sizes.append(4)
    var path = _main_file("batches.arrow", sizes)
    var morsels = _source(
        path,
        _spec_schema(
            "id", ArrowType.INT64, "v", ArrowType.FLOAT64, "s", ArrowType.STRING
        ),
        4,
    )
    _check_main_rows(morsels, _total(sizes), 0, 1, 2)


def test_an_lz4_body_is_read() raises:
    var sizes = List[Int]()
    sizes.append(6)
    sizes.append(7)
    var path = _main_file("lz4.arrow", sizes, _LZ4)
    var morsels = _source(
        path,
        _spec_schema(
            "s", ArrowType.STRING, "v", ArrowType.FLOAT64, "id", ArrowType.INT64
        ),
        5,
    )
    _check_main_rows(morsels, 13, 2, 1, 0)


def test_a_zstd_body_is_read() raises:
    var sizes = List[Int]()
    sizes.append(6)
    sizes.append(7)
    var path = _main_file("zstd.arrow", sizes, _ZSTD)
    var morsels = _source(
        path,
        _spec_schema(
            "s", ArrowType.STRING, "v", ArrowType.FLOAT64, "id", ArrowType.INT64
        ),
        5,
    )
    _check_main_rows(morsels, 13, 2, 1, 0)


def test_a_dictionary_string_column_is_read_as_strings() raises:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(Field.dictionary("k", ArrowType.INT32, True))
    var file = _FileBytes(sb.build())
    var dictionary: List[String] = [String("red"), String("green"), String("blue")]
    file.dictionary(1, dictionary)
    # k of row g is dictionary[g % 3], NULL when g % 4 == 3.
    for base in range(0, 12, 6):
        var ids = PrimitiveArray[DType.int64].allocate(6)
        var codes = PrimitiveArray[DType.int32].allocate_nullable(6)
        for i in range(6):
            var g = base + i
            ids.set(i, Int64(g))
            if g % 4 == 3:
                codes._set_null(i)
            else:
                codes.set(i, Int32(g % 3))
        var cols = Slab[Column[HeapRegion]]()
        cols.append(Column.from_primitive[DType.int64](ids^))
        cols.append(
            Column.from_dictionary(
                StringDictionaryArray.from_parts(
                    codes^, StringArray.from_strings(dictionary)
                )
            )
        )
        file.add(cols^, _PLAIN)
    var path = file.write("dictionary.arrow")
    var morsels = _source(
        path, _spec_schema("k", ArrowType.STRING, "id", ArrowType.INT64), 5
    )
    assert_true(morsels[0].batch.schema.field_arrow_type(0) == ArrowType.STRING)
    var ids = _ints(morsels, 1)
    var k = _strings(morsels, 0)
    var k_null = _nulls(morsels, 0)
    assert_equal(len(ids), 12)
    for g in range(12):
        assert_equal(ids[g], g)
        assert_equal(k_null[g], g % 4 == 3, "k null of row " + String(g))
        if g % 4 != 3:
            assert_equal(k[g], dictionary[g % 3], "k of row " + String(g))


def test_a_timestamp_keeps_its_unit_and_timezone() raises:
    # Row g: at = g * 1_000_000_007 ns (UTC), naive = g * 1_500 ms, d = 19000 + g
    # days; `at` is NULL when g % 3 == 1.
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(
        Field.timestamp("at", ArrowType.TIMESTAMP_NS, String("UTC"), True)
    )
    sb.add_field(
        Field.timestamp("naive", ArrowType.TIMESTAMP_MS, String(""), True)
    )
    sb.add_field(Field("d", ArrowType.DATE32, True))
    var file = _FileBytes(sb.build())
    for base in range(0, 10, 5):
        var ids = PrimitiveArray[DType.int64].allocate(5)
        var at = PrimitiveArray[DType.int64].allocate_nullable(5)
        var naive = PrimitiveArray[DType.int64].allocate(5)
        var d = PrimitiveArray[DType.int32].allocate(5)
        for i in range(5):
            var g = base + i
            ids.set(i, Int64(g))
            if g % 3 == 1:
                at._set_null(i)
            else:
                at.set(i, Int64(g) * 1000000007)
            naive.set(i, Int64(g) * 1500)
            d.set(i, Int32(19000 + g))
        var cols = Slab[Column[HeapRegion]]()
        cols.append(Column.from_primitive[DType.int64](ids^))
        cols.append(
            Column.from_primitive_with_arrow_type[DType.int64](
                at, ArrowType.TIMESTAMP_NS
            )
        )
        cols.append(
            Column.from_primitive_with_arrow_type[DType.int64](
                naive, ArrowType.TIMESTAMP_MS
            )
        )
        cols.append(
            Column.from_primitive_with_arrow_type[DType.int32](
                d, ArrowType.DATE32
            )
        )
        file.add(cols^, _PLAIN)
    var path = file.write("temporal.arrow")
    var want = SchemaBuilder()
    want.add_field(Field("d", ArrowType.DATE32, True))
    want.add_field(
        Field.timestamp("at", ArrowType.TIMESTAMP_NS, String("UTC"), True)
    )
    want.add_field(
        Field.timestamp("naive", ArrowType.TIMESTAMP_MS, String(""), True)
    )
    want.add_field(Field("id", ArrowType.INT64, True))
    var morsels = _source(path, want.build(), 4)
    ref schema = morsels[0].batch.schema
    assert_equal(schema.num_columns(), 4)
    assert_true(schema.field_arrow_type(0) == ArrowType.DATE32)
    assert_true(schema.field_arrow_type(1) == ArrowType.TIMESTAMP_NS)
    assert_equal(schema.field_tz(1), "UTC")
    assert_true(schema.field_arrow_type(2) == ArrowType.TIMESTAMP_MS)
    assert_equal(schema.field_tz(2), "")
    var ids = _ints(morsels, 3)
    var at_null = _nulls(morsels, 1)
    var order = _in_position_order(morsels)
    var at = List[Int]()
    var naive = List[Int]()
    var d = List[Int]()
    for k in range(len(order)):
        ref batch = morsels[order[k]].batch
        var at_v = batch.column_at(1).as_primitive[DType.int64]()
        var naive_v = batch.column_at(2).as_primitive[DType.int64]()
        var d_v = batch.column_at(0).as_primitive[DType.int32]()
        for i in range(batch.num_rows()):
            at.append(Int(at_v.get(i)))
            naive.append(Int(naive_v.get(i)))
            d.append(Int(d_v.get(i)))
    assert_equal(len(ids), 10)
    for g in range(10):
        assert_equal(ids[g], g)
        assert_equal(at_null[g], g % 3 == 1, "at null of row " + String(g))
        if g % 3 != 1:
            assert_equal(at[g], g * 1000000007, "at of row " + String(g))
        assert_equal(naive[g], g * 1500, "naive of row " + String(g))
        assert_equal(d[g], 19000 + g, "d of row " + String(g))


def test_a_large_string_column_is_refused_by_name() raises:
    # The engine cannot cut a large_string column into morsels, so a spec that
    # names one is refused before the file is read; a spec that leaves it out
    # reads the rest of the file.
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(Field("l", ArrowType.LARGE_STRING, True))
    var file = _FileBytes(sb.build())
    var ids = PrimitiveArray[DType.int64].allocate(6)
    var vals = List[String]()
    for i in range(6):
        ids.set(i, Int64(i))
        vals.append("L" + String(i))
    var cols = Slab[Column[HeapRegion]]()
    cols.append(Column.from_primitive[DType.int64](ids^))
    cols.append(Column.from_large_string(LargeStringArray.from_strings(vals)))
    file.add(cols^, _PLAIN)
    var path = file.write("large_string.arrow")
    assert_equal(
        _refusal(
            path,
            _spec_schema("l", ArrowType.LARGE_STRING, "id", ArrowType.INT64),
        ),
        _cannot_be_read(path)
        + "column 'l' is large_string, which the engine cannot cut into"
        " morsels yet",
    )
    var morsels = _source(path, _spec_schema("id", ArrowType.INT64), 4)
    var got = _ints(morsels, 0)
    assert_equal(len(got), 6)
    for i in range(6):
        assert_equal(got[i], i)


def test_a_large_string_column_bound_as_string_is_narrowed() raises:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(Field("l", ArrowType.LARGE_STRING, True))
    var file = _FileBytes(sb.build())
    var ids = PrimitiveArray[DType.int64].allocate(7)
    var vals = List[String]()
    var valid = List[Bool]()
    for i in range(7):
        ids.set(i, Int64(i))
        vals.append("long" + String(i * 11))
        valid.append(i != 4)
    var wide = LargeStringArray.from_strings_with_validity(vals, valid)
    var cols = Slab[Column[HeapRegion]]()
    cols.append(Column.from_primitive[DType.int64](ids^))
    cols.append(Column.from_large_string(wide^))
    file.add(cols^, _PLAIN)
    var path = file.write("large_string_narrowed.arrow")
    var morsels = _source(
        path, _spec_schema("l", ArrowType.STRING, "id", ArrowType.INT64), 3
    )
    var got = _strings(morsels, 0)
    var nulls = _nulls(morsels, 0)
    var got_ids = _ints(morsels, 1)
    assert_equal(len(got), 7)
    for i in range(7):
        assert_equal(got_ids[i], i)
        assert_equal(nulls[i], i == 4, "l null of row " + String(i))
        if i != 4:
            assert_equal(got[i], "long" + String(i * 11))


def test_an_empty_file_is_no_row_at_the_schema() raises:
    var file = _FileBytes(_main_file_schema())
    var path = file.write("empty.arrow")
    var spec = SourceSpecPod.arrow_ipc(
        path, _spec_schema("id", ArrowType.INT64, "s", ArrowType.STRING)
    )
    var src = build_arrow_ipc_source(spec, 2)
    var schema = src.output_schema()
    assert_equal(schema.num_columns(), 2)
    assert_equal(schema.field_name(0), "id")
    assert_equal(schema.field_name(1), "s")
    assert_equal(len(_drain(src)), 0)


def _no_column() -> Schema:
    var sb = SchemaBuilder()
    return sb.build()


def test_a_spec_of_no_column_counts_the_rows() raises:
    var sizes = List[Int]()
    sizes.append(5)
    sizes.append(9)
    var counted = _source(_main_file("count.arrow", sizes), _no_column(), 4)
    assert_equal(_rows(counted), 14)
    var file = _FileBytes(_main_file_schema())
    var none = _source(file.write("count_empty.arrow"), _no_column())
    assert_equal(_rows(none), 0)


# ---- refusals ----------------------------------------------------------------


def test_a_column_bound_at_another_type_is_refused() raises:
    var sizes = List[Int]()
    sizes.append(4)
    var path = _main_file("retyped.arrow", sizes)
    assert_equal(
        _refusal(path, _spec_schema("s", ArrowType.STRING, "id", ArrowType.STRING)),
        _cannot_be_read(path)
        + "column 'id' was bound as string but the file holds it as int64"
        " (the file changed after the plan was bound)",
    )
    # The same column at the type the file holds is read.
    assert_equal(
        _refusal(path, _spec_schema("s", ArrowType.STRING, "id", ArrowType.INT64)),
        "",
    )


def test_a_column_bound_at_another_timezone_is_refused() raises:
    var sb = SchemaBuilder()
    sb.add_field(
        Field.timestamp("at", ArrowType.TIMESTAMP_NS, String("UTC"), True)
    )
    var file = _FileBytes(sb.build())
    var at = PrimitiveArray[DType.int64].allocate(3)
    for i in range(3):
        at.set(i, Int64(i))
    var cols = Slab[Column[HeapRegion]]()
    cols.append(
        Column.from_primitive_with_arrow_type[DType.int64](
            at, ArrowType.TIMESTAMP_NS
        )
    )
    file.add(cols^, _PLAIN)
    var path = file.write("timezone.arrow")

    var naive = SchemaBuilder()
    naive.add_field(
        Field.timestamp("at", ArrowType.TIMESTAMP_NS, String(""), True)
    )
    assert_equal(
        _refusal(path, naive.build()),
        _cannot_be_read(path)
        + "column 'at' was bound as timestamp[ns] but the file holds it as"
        " timestamp[ns] with timezone 'UTC' (the file changed after the plan"
        " was bound)",
    )
    var other_unit = SchemaBuilder()
    other_unit.add_field(
        Field.timestamp("at", ArrowType.TIMESTAMP_US, String("UTC"), True)
    )
    assert_equal(
        _refusal(path, other_unit.build()),
        _cannot_be_read(path)
        + "column 'at' was bound as timestamp[us] with timezone 'UTC' but the"
        " file holds it as timestamp[ns] with timezone 'UTC' (the file changed"
        " after the plan was bound)",
    )
    var same = SchemaBuilder()
    same.add_field(
        Field.timestamp("at", ArrowType.TIMESTAMP_NS, String("UTC"), True)
    )
    assert_equal(_refusal(path, same.build()), "")


def test_a_column_the_file_lacks_is_refused() raises:
    var sizes = List[Int]()
    sizes.append(4)
    var path = _main_file("lacks.arrow", sizes)
    assert_equal(
        _refusal(path, _spec_schema("id", ArrowType.INT64, "zz", ArrowType.INT64)),
        _cannot_be_read(path)
        + "the file has no column 'zz' (the file changed after the plan was"
        " bound)",
    )


def test_a_missing_file_is_refused_naming_it() raises:
    var path = test_tmpdir() + "/absent.arrow"
    var msg = _refusal(path, _spec_schema("id", ArrowType.INT64))
    assert_true(msg.startswith(_cannot_be_read(path)), msg)
    assert_true(msg.byte_length() > _cannot_be_read(path).byte_length(), msg)


def test_an_arrow_ipc_stream_is_refused_naming_the_file() raises:
    # A stream: the schema message, one record batch and the end-of-stream
    # marker, with no ARROW1 magic and no footer.
    var out = List[UInt8]()
    _append(out, encode_schema_message(_main_file_schema()))
    _append(out, encode_record_batch_message(_main_cols(0, 4)))
    _append(out, arrow_ipc_eos_bytes())
    var path = test_tmpdir() + "/stream.arrows"
    _store(path, out)
    var msg = _refusal(path, _spec_schema("id", ArrowType.INT64))
    assert_true(msg.startswith(_cannot_be_read(path)), msg)
    assert_true("ARROW1" in msg, msg)


def test_a_spec_with_no_path_is_refused() raises:
    var spec = SourceSpecPod.arrow_ipc(String(""), _spec_schema("id", ArrowType.INT64))
    with assert_raises(
        contains="pipeline_exec: an Arrow IPC source names no path"
    ):
        _ = build_arrow_ipc_source(spec, 2)


# ---- through the builder and run_plan ----------------------------------------


def _segment(
    path: String, var schema: Schema, var ops: Slab[MorselOp]
) -> SegmentDescPod:
    return SegmentDescPod(
        0,
        SOURCE_ARROW_IPC,
        SourceSpecPod.arrow_ipc(String(path), schema^),
        ops^,
        SINK_COLLECT,
        KEY_DTYPE_NONE,
        SINK_ORIENT_COLUMNAR,
        -1,
        0,
        List[Int](),
        List[UInt8](),
        order_key_kind=ORDER_NONE,
        morsel_rows=2,
    )


def _plan_rows(path: String, workers: Int) raises -> RecordBatch:
    var cache = ParquetMetadataCache()
    var pool = ExprPool()
    var nf = 0
    var builder = RealBuilder[origin_of(cache), origin_of(pool), origin_of(nf)](
        cache, pool
    )
    var dispatch = InlineDispatch()
    var keep = Expr.binary(
        BIN_GE, Expr.col_ref("id"), Expr.literal(ScalarValue.from_int(3))
    )
    var names = List[String]()
    names.append("s")
    names.append("id")
    var descs = List[SegmentDescPod]()
    descs.append(
        _segment(
            path,
            _spec_schema("id", ArrowType.INT64, "s", ArrowType.STRING),
            chain(MorselOp.filter(keep^), project_columns(names)),
        )
    )
    var out = run_plan(descs, builder, dispatch, workers, CancellationToken.new())
    return out.take(0)


def test_a_plan_over_an_arrow_ipc_file_runs_end_to_end() raises:
    var sizes = List[Int]()
    sizes.append(4)
    sizes.append(4)
    sizes.append(4)
    var path = _main_file("plan.arrow", sizes)
    for workers in range(1, 4, 2):
        var batch = _plan_rows(path, workers)
        var names = column_names(batch)
        assert_equal(len(names), 2)
        assert_equal(names[0], "s")
        assert_equal(names[1], "id")
        var ids = int64_column(batch, 1)
        var s = string_column(batch, 0)
        var s_null = null_column(batch, 0)
        assert_equal(len(ids), 9)
        for i in range(9):
            var g = i + 3
            assert_equal(ids[i], g)
            assert_equal(s_null[i], _s_is_null(g))
            if not _s_is_null(g):
                assert_equal(s[i], "s" + String(g))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
