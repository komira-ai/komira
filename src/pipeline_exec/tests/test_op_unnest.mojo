# =============================================================================
# OP_UNNEST
# =============================================================================
#
# Every test runs `UnnestOp` on morsels of (id INT64, xs LIST, name STRING).
# What these tests prove:
#
#   * A list of two elements gives two rows with the other columns repeated;
#     rows of lists of different lengths come out in input order and then list
#     order.
#   * An empty list and a NULL list (whose offsets span elements the list does
#     not own) give no row, or with both flags one row whose element is NULL;
#     keep_empty alone keeps the empty list's row only, keep_null alone the
#     NULL list's row only.
#   * STRING and INT64 elements; a NULL element inside a list stays NULL; a
#     list column at a nonzero offset (a sliced list) unnests its own rows.
#   * Columns before and after the list column keep their order, names and
#     values; the list column is replaced in place by the element column. A
#     second LIST column and a STRUCT column beside it are repeated whole.
#   * The output schema holds the element type, nullable when the list's child
#     is nullable or either flag is set, and the other fields unchanged.
#   * A selection-masked input unnests only its selected rows.
#   * A batch whose output passes the chunk budget is emitted in chunks that
#     resume across HAVE_MORE_OUTPUT and hold every row once, in order; with
#     both flags set, an empty list's row that ends a chunk and a NULL list's
#     row that starts the next each come out once, on their own side.
#   * A morsel whose lists are all empty gives FILTERED_EMPTY, or with
#     keep_empty one NULL-element row per input row, also when the child has no
#     element at all. A morsel with no row gives FILTERED_EMPTY.
#   * An unknown column and a non-list column are refused by name; a spec that
#     is not an OP_UNNEST or names no column is refused.
#   * `RealBuilder` serves OP_UNNEST: a segment over a resident batch returns
#     the unnested rows and, over no input row, the unnested schema.

from std.builtin.swap import swap
from std.sys import size_of
from std.testing import (
    TestSuite,
    assert_equal,
    assert_false,
    assert_raises,
    assert_true,
)

from arrow.arrow_types import ArrowType
from arrow.column import Column
from byte_buffer.heap_region import HeapRegion
from arrow.column_builder import ColumnBuilder
from arrow.list_array import ListArray
from arrow.primitive_array import PrimitiveArray
from arrow.schema import (
    Field,
    RecordBatch,
    RecordBatchBuilder,
    SchemaBuilder,
)
from arrow.string_array import StringArray
from arrow.struct_array import StructArray
from async_api.token import CancellationToken
from byte_buffer.owned_aligned_buffer import OwnedAlignedBuffer
from morsel.morsel import Morsel
from parquet.runtime_footer_cache import ParquetMetadataCache
from physical_plan.physical_plan import MorselOp, SegmentDescPod
from pipeline_exec.fake_dispatch import InlineDispatch
from pipeline_exec.op_filter import FilterShared
from pipeline_exec.op_unnest import UNNEST_CHUNK_ROWS, UnnestOp, UnnestShared
from pipeline_exec.plan_harness import (
    batch_segment,
    chain,
    column_names,
    int64_column,
    null_column,
    string_column,
)
from pipeline_exec.real_builder import RealBuilder
from pipeline_exec.run_plan import run_plan
from plan_expr.expr import BIN_GE, Expr
from plan_expr.expr_pool import ExprPool
from plan_expr.scalar_value import ScalarValue


def _ids(n: Int) -> List[Int]:
    var out = List[Int]()
    for i in range(n):
        out.append(i)
    return out^


def _names_of(n: Int) -> List[String]:
    var out = List[String]()
    for i in range(n):
        out.append("n" + String(i))
    return out^


def _assemble(
    var ids: List[Int],
    var xs: Column[HeapRegion],
    var names: List[String],
    child_nullable: Bool = True,
) raises -> RecordBatch:
    """A batch (id INT64, xs LIST<item>, name STRING) around the list column
    `xs`, whose item type is read from its child."""
    var item = xs.child_at(0).arrow_type
    var id_arr = PrimitiveArray[DType.int64].allocate(len(ids))
    for i in range(len(ids)):
        id_arr.set(i, Int64(ids[i]))
    var sb = SchemaBuilder()
    var builder = RecordBatchBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    builder.add_column(Column.from_primitive[DType.int64](id_arr^))
    sb.add_field(Field.list_of("xs", item, True, child_nullable))
    builder.add_column(xs^)
    sb.add_field(Field("name", ArrowType.STRING, False))
    builder.add_column(Column.from_string(StringArray.from_strings(names)))
    return builder.build(sb.build())


def _int_batch(lists: List[List[Int]], valid: List[Bool]) raises -> RecordBatch:
    var xs = Column.from_list(ListArray.from_int_lists_nullable(lists, valid))
    return _assemble(_ids(len(lists)), xs^, _names_of(len(lists)))


def _valid(n: Int) -> List[Bool]:
    return List[Bool](length=n, fill=True)


def _op(keep_empty: Bool) raises -> UnnestOp:
    """An unnest with both flags `keep_empty` (pandas when True, SQL when
    False)."""
    return UnnestShared(MorselOp.unnest("xs", keep_empty, keep_empty)).make()


def _run_flags(
    var batch: RecordBatch, keep_empty: Bool, keep_null: Bool
) raises -> Morsel:
    var op = UnnestShared(MorselOp.unnest("xs", keep_empty, keep_null)).make()
    var m = Morsel(batch^, 0, 0)
    var rc = op.execute(m)
    assert_true(rc.is_need_more_input())
    return m^


def _one_empty_one_null() raises -> RecordBatch:
    """Rows [1], [], NULL (whose offsets span [7, 8, 9]), [2]."""
    var lists = List[List[Int]]()
    lists.append([1])
    lists.append(List[Int]())
    lists.append([7, 8, 9])
    lists.append([2])
    var valid = _valid(4)
    valid[2] = False
    return _int_batch(lists, valid)


def _expect(got: List[Int], want: List[Int]) raises:
    assert_equal(len(got), len(want))
    for i in range(len(want)):
        assert_equal(got[i], want[i], "element " + String(i))


def _run(var batch: RecordBatch, keep_empty: Bool) raises -> Morsel:
    var op = _op(keep_empty)
    var m = Morsel(batch^, 0, 0)
    var rc = op.execute(m)
    assert_true(rc.is_need_more_input())
    return m^


def test_a_list_of_two_elements_gives_two_rows_with_the_id_repeated() raises:
    var lists = List[List[Int]]()
    lists.append([10, 11])
    var m = _run(_int_batch(lists, _valid(1)), False)
    assert_equal(m.num_rows(), 2)
    _expect(int64_column(m.batch, 0), [0, 0])
    _expect(int64_column(m.batch, 1), [10, 11])
    var names = string_column(m.batch, 2)
    assert_equal(names[0], "n0")
    assert_equal(names[1], "n0")


def test_rows_of_different_lengths_keep_input_then_list_order() raises:
    var lists = List[List[Int]]()
    lists.append([1, 2, 3])
    lists.append([4])
    lists.append([5, 6])
    var m = _run(_int_batch(lists, _valid(3)), False)
    _expect(int64_column(m.batch, 0), [0, 0, 0, 1, 2, 2])
    _expect(int64_column(m.batch, 1), [1, 2, 3, 4, 5, 6])


def test_an_empty_or_null_list_gives_no_row_without_keep_empty() raises:
    var lists = List[List[Int]]()
    lists.append([1])
    lists.append(List[Int]())
    lists.append([7, 8, 9])  # a NULL list that still spans elements
    lists.append([2])
    var valid = _valid(4)
    valid[2] = False
    var m = _run(_int_batch(lists, valid), False)
    _expect(int64_column(m.batch, 0), [0, 3])
    _expect(int64_column(m.batch, 1), [1, 2])
    assert_false(m.batch.column_at(1).is_null_at(0))


def test_keep_empty_alone_keeps_the_empty_list_and_drops_the_null_list() raises:
    """polars `explode(empty_as_null=True, keep_nulls=False)`."""
    var m = _run_flags(_one_empty_one_null(), True, False)
    _expect(int64_column(m.batch, 0), [0, 1, 3])
    var nulls = null_column(m.batch, 1)
    assert_false(nulls[0])
    assert_true(nulls[1])
    assert_false(nulls[2])
    assert_true(m.batch.schema.field_nullable(1))


def test_keep_null_alone_keeps_the_null_list_and_drops_the_empty_list() raises:
    """polars `explode(empty_as_null=False, keep_nulls=True)`, the default
    of polars 2."""
    var m = _run_flags(_one_empty_one_null(), False, True)
    _expect(int64_column(m.batch, 0), [0, 2, 3])
    var nulls = null_column(m.batch, 1)
    assert_false(nulls[0])
    assert_true(nulls[1])
    assert_false(nulls[2])
    var xs = int64_column(m.batch, 1)
    assert_equal(xs[0], 1)
    assert_equal(xs[2], 2)
    assert_true(m.batch.schema.field_nullable(1))


def test_a_list_and_a_struct_column_beside_the_unnested_one_repeat() raises:
    """A second LIST column and a STRUCT column beside the unnested list are
    repeated whole on each of their row's output rows: two explodes one
    after the other, and a struct carried through. Catches a fixed-width
    gather of a nested column (it raised: a list has no byte width)."""
    var xs_lists = List[List[Int]]()
    xs_lists.append([1, 2])
    xs_lists.append([3])
    var ys_lists = List[List[Int]]()
    ys_lists.append([10, 20, 30])
    ys_lists.append(List[Int]())
    var ids = PrimitiveArray[DType.int64].allocate(2)
    ids.set(0, Int64(7))
    ids.set(1, Int64(8))
    var names: List[String] = ["f"]
    var tagged = PrimitiveArray[DType.int64].allocate(2)
    tagged.set(0, Int64(70))
    tagged.set(1, Int64(80))
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(Field.list_of("xs", ArrowType.INT64, True))
    sb.add_field(Field.list_of("ys", ArrowType.INT64, True))
    var st = Field("s", ArrowType.STRUCT, True)
    st.add_child(String("f"), ArrowType.INT64, False)
    sb.add_field(st^)
    var builder = RecordBatchBuilder()
    builder.add_column(Column.from_primitive[DType.int64](ids^))
    builder.add_column(Column.from_list(ListArray.from_int_lists(xs_lists)))
    builder.add_column(Column.from_list(ListArray.from_int_lists(ys_lists)))
    builder.add_column(
        Column.from_struct(
            StructArray.from_columns_1(
                names, Column.from_primitive[DType.int64](tagged^)
            )
        )
    )
    var m = _run_flags(builder.build(sb.build()), False, False)
    _expect(int64_column(m.batch, 0), [7, 7, 8])
    _expect(int64_column(m.batch, 1), [1, 2, 3])
    var ys = m.batch.column_at(2).as_list()
    assert_equal(ys.get_length(0), 3)
    assert_equal(ys.get_length(1), 3)
    assert_equal(ys.get_length(2), 0)
    var ys_child = ys.child.as_primitive[DType.int64]()
    assert_equal(ys_child.get(ys.get_offset(1) + 2), Int64(30))
    assert_true(m.batch.column_at(3).arrow_type == ArrowType.STRUCT)
    var f = m.batch.column_at(3).child_at(0).as_primitive[DType.int64]()
    assert_equal(f.get(0), Int64(70))
    assert_equal(f.get(1), Int64(70))
    assert_equal(f.get(2), Int64(80))


def test_an_empty_or_null_list_gives_one_null_row_with_keep_empty() raises:
    var lists = List[List[Int]]()
    lists.append([1])
    lists.append(List[Int]())
    lists.append([7, 8, 9])
    lists.append([2, 3])
    var valid = _valid(4)
    valid[2] = False
    var m = _run(_int_batch(lists, valid), True)
    _expect(int64_column(m.batch, 0), [0, 1, 2, 3, 3])
    var nulls = null_column(m.batch, 1)
    assert_false(nulls[0])
    assert_true(nulls[1])
    assert_true(nulls[2])
    assert_false(nulls[3])
    assert_false(nulls[4])
    var xs = int64_column(m.batch, 1)
    assert_equal(xs[0], 1)
    assert_equal(xs[3], 2)
    assert_equal(xs[4], 3)
    var names = string_column(m.batch, 2)
    assert_equal(names[1], "n1")
    assert_equal(names[2], "n2")


def test_string_elements_unnest_and_a_null_list_keeps_one_null_row() raises:
    var lists = List[List[String]]()
    lists.append(["a", "bb"])
    lists.append(List[String]())
    lists.append(["ccc"])
    var valid = _valid(3)
    valid[1] = False
    var xs = Column.from_list(ListArray.from_string_lists(lists, valid))
    var m = _run(_assemble(_ids(3), xs^, _names_of(3)), True)
    assert_equal(m.num_rows(), 4)
    _expect(int64_column(m.batch, 0), [0, 0, 1, 2])
    var got = string_column(m.batch, 1)
    assert_equal(got[0], "a")
    assert_equal(got[1], "bb")
    assert_equal(got[3], "ccc")
    var nulls = null_column(m.batch, 1)
    assert_true(nulls[2])
    assert_false(nulls[3])
    assert_true(m.batch.schema.field_arrow_type(1) == ArrowType.STRING)


def _list_with_null_elements() raises -> Column[HeapRegion]:
    """Two lists, [5, NULL, 6] and [NULL]."""
    var child = ColumnBuilder[DType.int64].with_capacity(4)
    child.append(Int64(5))
    child.append_null()
    child.append(Int64(6))
    child.append_null()
    var offsets = OwnedAlignedBuffer(3 * size_of[Int32]())
    offsets.set_typed[Int32](0, Int32(0))
    offsets.set_typed[Int32](1, Int32(3))
    offsets.set_typed[Int32](2, Int32(4))
    offsets.set_length(Int64(3 * size_of[Int32]()))
    var arr = ListArray(offsets^, child^.materialize(), None, 2, 0)
    return Column.from_list(arr^)


def _offset_lists() raises -> RecordBatch:
    """Rows of a LIST column viewed from row 1: [1], [2, 3], NULL (spanning
    [9, 9]) and [4, 5, 6], with `_offset` 1 and 3 rows, so the batch's rows
    are [2, 3], NULL, [4, 5, 6] (a sliced list)."""
    var lists = List[List[Int]]()
    lists.append([1])
    lists.append([2, 3])
    lists.append([9, 9])
    lists.append([4, 5, 6])
    var valid = _valid(4)
    valid[2] = False
    var xs = Column.from_list(ListArray.from_int_lists_nullable(lists, valid))
    xs._offset = 1
    xs._length = 3
    return _assemble(_ids(3), xs^, _names_of(3))


def test_a_list_column_at_a_nonzero_offset_reads_its_own_rows() raises:
    """A list column whose rows start at `_offset` 1 unnests its own rows:
    the offsets, the NULL bit and the elements are read at `_offset + row`.
    Catches a read from row 0 (it would give [1] first)."""
    var m = _run_flags(_offset_lists(), False, False)
    _expect(int64_column(m.batch, 0), [0, 0, 2, 2, 2])
    _expect(int64_column(m.batch, 1), [2, 3, 4, 5, 6])
    var kept = _run_flags(_offset_lists(), False, True)
    _expect(int64_column(kept.batch, 0), [0, 0, 1, 2, 2, 2])
    var nulls = null_column(kept.batch, 1)
    assert_false(nulls[1])
    assert_true(nulls[2])
    assert_false(nulls[3])


def test_a_null_element_inside_a_list_stays_null() raises:
    var m = _run(
        _assemble(_ids(2), _list_with_null_elements(), _names_of(2)), False
    )
    _expect(int64_column(m.batch, 0), [0, 0, 0, 1])
    var nulls = null_column(m.batch, 1)
    assert_false(nulls[0])
    assert_true(nulls[1])
    assert_false(nulls[2])
    assert_true(nulls[3])
    assert_equal(int64_column(m.batch, 1)[0], 5)
    assert_equal(int64_column(m.batch, 1)[2], 6)


def test_the_list_column_is_replaced_in_place_and_the_others_repeat() raises:
    var lists = List[List[Int]]()
    lists.append([1, 2])
    lists.append([3])
    var m = _run(_int_batch(lists, _valid(2)), False)
    var names = column_names(m.batch)
    assert_equal(len(names), 3)
    assert_equal(names[0], "id")
    assert_equal(names[1], "xs")
    assert_equal(names[2], "name")
    var got = string_column(m.batch, 2)
    assert_equal(got[0], "n0")
    assert_equal(got[1], "n0")
    assert_equal(got[2], "n1")
    assert_true(m.batch.schema.field_arrow_type(0) == ArrowType.INT64)
    assert_true(m.batch.schema.field_arrow_type(1) == ArrowType.INT64)
    assert_true(m.batch.schema.field_arrow_type(2) == ArrowType.STRING)


def test_the_output_field_is_the_element_type_nullable_by_child_or_either_flag() raises:
    var lists = List[List[Int]]()
    lists.append([1])
    var batch = _int_batch(lists, _valid(1))
    var plain = UnnestShared(MorselOp.unnest("xs", False, False)).output_schema(
        batch.schema
    )
    assert_true(plain.field_arrow_type(1) == ArrowType.INT64)
    assert_true(plain.field_nullable(1))  # the child is nullable
    assert_false(plain.field_nullable(0))
    assert_equal(plain.field_name(1), "xs")

    var xs = Column.from_list(ListArray.from_int_lists(lists))
    var strict = _assemble(_ids(1), xs^, _names_of(1), child_nullable=False)
    var no_null = UnnestShared(MorselOp.unnest("xs", False, False)).output_schema(
        strict.schema
    )
    assert_false(no_null.field_nullable(1))
    var kept = UnnestShared(MorselOp.unnest("xs", True, True)).output_schema(
        strict.schema
    )
    assert_true(kept.field_nullable(1))
    assert_false(kept.field_nullable(2))
    # Over an element that is never NULL, each flag alone is what makes the
    # field nullable.
    var empty_only = UnnestShared(MorselOp.unnest("xs", True, False)).output_schema(
        strict.schema
    )
    assert_true(empty_only.field_nullable(1))
    var null_only = UnnestShared(MorselOp.unnest("xs", False, True)).output_schema(
        strict.schema
    )
    assert_true(null_only.field_nullable(1))


def test_a_selection_mask_limits_the_unnest_to_the_selected_rows() raises:
    var lists = List[List[Int]]()
    lists.append([1, 2])
    lists.append([3, 4])
    lists.append([5])
    lists.append([6, 7])
    var m = Morsel(_int_batch(lists, _valid(4)), 0, 0)
    var pred = Expr.binary(
        BIN_GE, Expr.col_ref("id"), Expr.literal(ScalarValue.from_int(2))
    )
    var filter = FilterShared(MorselOp.filter(pred^)).make()
    _ = filter.execute(m)
    assert_true(m.batch.has_selection_mask())
    var op = _op(False)
    var rc = op.execute(m)
    assert_true(rc.is_need_more_input())
    assert_false(m.batch.has_selection_mask())
    _expect(int64_column(m.batch, 0), [2, 3, 3])
    _expect(int64_column(m.batch, 1), [5, 6, 7])


def test_a_batch_past_the_chunk_budget_resumes_and_holds_every_row_once() raises:
    var n = UNNEST_CHUNK_ROWS + 5000
    var lists = List[List[Int]]()
    for i in range(n):
        lists.append([i * 2, i * 2 + 1])
    var op = _op(False)
    var m = Morsel(_int_batch(lists, _valid(n)), 0, 0)
    var rc = op.execute(m)
    var chunks = 0
    var next_id = 0
    var next_value = 0
    while True:
        assert_true(m.num_rows() > 0)
        assert_true(m.num_rows() <= UNNEST_CHUNK_ROWS)
        var ids = int64_column(m.batch, 0)
        var values = int64_column(m.batch, 1)
        for i in range(len(ids)):
            assert_equal(ids[i], next_id // 2)
            assert_equal(values[i], next_value)
            next_id += 1
            next_value += 1
        chunks += 1
        if not rc.is_have_more_output():
            break
        var shell = RecordBatch()
        swap(shell, m.batch)
        rc = op.execute(m)
    assert_true(rc.is_need_more_input())
    assert_equal(next_id, n * 2)
    assert_true(chunks >= 3)


def test_kept_empty_and_null_rows_at_a_chunk_boundary_resume_once_each() raises:
    """With both flags set, the first chunk ends on an empty list's row and
    the second starts on a NULL list's row (whose offsets span elements it
    does not own): each gives exactly one NULL-element row, on its own side
    of the boundary, and the rows after it resume at the right elements."""
    var b = UNNEST_CHUNK_ROWS
    var lists = List[List[Int]]()
    for i in range(b - 1):
        lists.append([i])
    lists.append(List[Int]())  # row b - 1: empty, the first chunk's last row
    lists.append([7, 8, 9])  # row b: NULL, the second chunk's first row
    lists.append([5, 6])  # row b + 1
    lists.append(List[Int]())  # row b + 2: empty
    lists.append([4])  # row b + 3: NULL
    var valid = _valid(b + 4)
    valid[b] = False
    valid[b + 3] = False
    var op = UnnestShared(MorselOp.unnest("xs", True, True)).make()
    var m = Morsel(_int_batch(lists, valid), 0, 0)

    var rc = op.execute(m)
    assert_true(rc.is_have_more_output())
    assert_equal(m.num_rows(), b)
    var ids = int64_column(m.batch, 0)
    var values = int64_column(m.batch, 1)
    var nulls = null_column(m.batch, 1)
    for i in range(b - 1):
        assert_equal(ids[i], i)
        assert_equal(values[i], i)
        assert_false(nulls[i])
    assert_equal(ids[b - 1], b - 1)
    assert_true(nulls[b - 1])

    var shell = RecordBatch()
    swap(shell, m.batch)
    rc = op.execute(m)
    assert_true(rc.is_need_more_input())
    _expect(int64_column(m.batch, 0), [b, b + 1, b + 1, b + 2, b + 3])
    var tail_values = int64_column(m.batch, 1)
    var tail_nulls = null_column(m.batch, 1)
    assert_equal(len(tail_nulls), 5)
    assert_true(tail_nulls[0])
    assert_false(tail_nulls[1])
    assert_false(tail_nulls[2])
    assert_true(tail_nulls[3])
    assert_true(tail_nulls[4])
    assert_equal(tail_values[1], 5)
    assert_equal(tail_values[2], 6)


def test_lists_that_are_all_empty_give_nothing_without_keep_empty() raises:
    var lists = List[List[Int]]()
    lists.append(List[Int]())
    lists.append(List[Int]())
    var op = _op(False)
    var m = Morsel(_int_batch(lists, _valid(2)), 0, 0)
    var rc = op.execute(m)
    assert_true(rc.is_filtered_empty())
    assert_equal(m.num_rows(), 0)
    # The operator is ready for the next morsel.
    var next = List[List[Int]]()
    next.append([9])
    var m2 = Morsel(_int_batch(next, _valid(1)), 0, 0)
    assert_true(op.execute(m2).is_need_more_input())
    _expect(int64_column(m2.batch, 1), [9])


def test_lists_with_no_element_at_all_give_null_rows_with_keep_empty() raises:
    var lists = List[List[Int]]()
    lists.append(List[Int]())
    lists.append(List[Int]())
    lists.append(List[Int]())
    var valid = _valid(3)
    valid[1] = False
    var m = _run(_int_batch(lists, valid), True)
    assert_equal(m.num_rows(), 3)
    _expect(int64_column(m.batch, 0), [0, 1, 2])
    var nulls = null_column(m.batch, 1)
    for i in range(3):
        assert_true(nulls[i])
    var strings = List[List[String]]()
    strings.append(List[String]())
    var xs = Column.from_list(ListArray.from_string_lists(strings, _valid(1)))
    var ms = _run(_assemble(_ids(1), xs^, _names_of(1)), True)
    assert_equal(ms.num_rows(), 1)
    assert_true(ms.batch.column_at(1).is_null_at(0))


def test_a_morsel_with_no_row_is_dropped() raises:
    var lists = List[List[Int]]()
    var op = _op(True)
    var m = Morsel(_int_batch(lists, _valid(0)), 0, 0)
    assert_true(op.execute(m).is_filtered_empty())


def test_an_unknown_column_and_a_non_list_column_are_refused_by_name() raises:
    var lists = List[List[Int]]()
    lists.append([1])
    var missing = UnnestShared(MorselOp.unnest("nope", False, False)).make()
    var m = Morsel(_int_batch(lists, _valid(1)), 0, 0)
    with assert_raises(contains="unnest: no column 'nope' in its input"):
        _ = missing.execute(m)
    var plain = UnnestShared(MorselOp.unnest("id", False, False)).make()
    var m2 = Morsel(_int_batch(lists, _valid(1)), 0, 0)
    with assert_raises(contains="unnest: column 'id' is not a list"):
        _ = plain.execute(m2)
    # `execute` took m2's batch before it raised: read a fresh one's schema.
    var fresh = _int_batch(lists, _valid(1))
    with assert_raises(contains="unnest: column 'name' is not a list"):
        _ = UnnestShared(MorselOp.unnest("name", True, True)).output_schema(
            fresh.schema
        )


def test_a_spec_that_is_not_an_unnest_or_names_no_column_is_refused() raises:
    with assert_raises(contains="an OP_UNNEST spec is expected"):
        _ = UnnestShared(MorselOp.limit(3))
    with assert_raises(contains="an OP_UNNEST names no column"):
        _ = UnnestShared(MorselOp.unnest("", False, False))


def test_the_real_builder_serves_unnest_over_a_resident_batch() raises:
    var cache = ParquetMetadataCache()
    var pool = ExprPool()
    var nf = 0
    var builder = RealBuilder[origin_of(cache), origin_of(pool), origin_of(nf)](
        cache, pool
    )
    var lists = List[List[Int]]()
    lists.append([1, 2])
    lists.append(List[Int]())
    lists.append([3])
    var handle = builder.add_resident(_int_batch(lists, _valid(3)))
    var descs = List[SegmentDescPod]()
    descs.append(
        batch_segment(0, handle, chain(MorselOp.unnest("xs", True, True)), 2)
    )
    var dispatch = InlineDispatch()
    var out = run_plan(descs, builder, dispatch, 1, CancellationToken.new())
    var batch = out.take(0)
    assert_equal(batch.num_rows(), 4)
    _expect(int64_column(batch, 0), [0, 0, 1, 2])
    var nulls = null_column(batch, 1)
    assert_false(nulls[0])
    assert_true(nulls[2])
    assert_false(nulls[3])
    assert_true(batch.schema.field_arrow_type(1) == ArrowType.INT64)

    # A segment that reaches no input row still has the unnested schema.
    var none = List[SegmentDescPod]()
    none.append(
        batch_segment(
            0,
            builder.add_resident(_int_batch(List[List[Int]](), _valid(0))),
            chain(MorselOp.unnest("xs", False, False)),
            2,
        )
    )
    var empty = run_plan(none, builder, dispatch, 1, CancellationToken.new())
    var eb = empty.take(0)
    assert_equal(eb.num_rows(), 0)
    assert_true(eb.schema.field_arrow_type(1) == ArrowType.INT64)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
