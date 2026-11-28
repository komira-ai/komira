# =============================================================================
# split_record_batch: a LIST column cut into morsels (list_slice.mojo)
# =============================================================================
#
# A LIST column never takes the zero-copy view, so every LIST column of a
# batch split into more than one morsel takes the copy slice. What each test
# proves:
#   test_a_nullable_list_column_is_cut_into_whole_lists_per_morsel
#       lists [1, 2], [], NULL, [3], [4, 5, 6] in morsels of 2 rows: three
#       morsels of 2, 2 and 1 rows, each holding its own rows' lists in order,
#       the NULL list still NULL, the empty list empty; every morsel's
#       offsets start at 0, its child holds only its window's elements, and
#       the INT64 column beside it is cut to the same rows.
#   test_a_list_of_strings_is_cut_with_its_strings
#       a LIST<STRING> column of three rows in morsels of 2 keeps each row's
#       strings.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.list_array import ListArray
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, SchemaBuilder
from byte_buffer.heap_region import HeapRegion
from morsel.morsel import split_record_batch


def _ints_of(la: ListArray[HeapRegion], row: Int) raises -> String:
    """The elements of list `row`, comma separated."""
    var out = String("")
    var child = la.child.as_primitive[DType.int64]()
    var s = la.get_offset(row)
    for j in range(s, s + la.get_length(row)):
        if j > s:
            out += ","
        out += String(child.get(j))
    return out^


def _strings_of(la: ListArray[HeapRegion], row: Int) raises -> String:
    """The strings of list `row`, comma separated."""
    var xs = la.list_strings(row)
    var out = String("")
    for j in range(len(xs)):
        if j > 0:
            out += ","
        out += xs[j]
    return out^


def _int_lists_batch() raises -> RecordBatch:
    var lists = List[List[Int]]()
    lists.append([1, 2])
    lists.append(List[Int]())
    lists.append(List[Int]())
    lists.append([3])
    lists.append([4, 5, 6])
    var valid = List[Bool](length=5, fill=True)
    valid[2] = False
    var ids = PrimitiveArray[DType.int64].allocate(5)
    for i in range(5):
        ids.set(i, Int64(10 + i))
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(Field.list_of("xs", ArrowType.INT64, True))
    var b = RecordBatchBuilder()
    b.add_column(Column.from_primitive[DType.int64](ids^))
    b.add_column(Column.from_list(ListArray.from_int_lists_nullable(lists, valid)))
    return b.build(sb.build())


def test_a_nullable_list_column_is_cut_into_whole_lists_per_morsel() raises:
    var ma = split_record_batch(_int_lists_batch(), 2)
    assert_equal(len(ma), 3)
    assert_equal(ma[0].num_rows(), 2)
    assert_equal(ma[1].num_rows(), 2)
    assert_equal(ma[2].num_rows(), 1)

    var m0 = ma[0].batch.column_at(1).as_list()
    assert_equal(m0.get_offset(0), 0)
    assert_equal(m0.total_values(), 2)
    assert_equal(_ints_of(m0, 0), "1,2")
    assert_equal(_ints_of(m0, 1), "")
    assert_false(m0.is_null(0))
    assert_false(m0.is_null(1))

    ref c1 = ma[1].batch.column_at(1)
    assert_equal(c1._offset, 0)
    assert_equal(c1.null_count(), 1)
    var m1 = c1.as_list()
    assert_equal(m1.get_offset(0), 0)
    assert_equal(m1.total_values(), 1)
    assert_true(m1.is_null(0))
    assert_false(m1.is_null(1))
    assert_equal(_ints_of(m1, 1), "3")

    var m2 = ma[2].batch.column_at(1).as_list()
    assert_equal(m2.get_offset(0), 0)
    assert_equal(m2.total_values(), 3)
    assert_equal(_ints_of(m2, 0), "4,5,6")

    assert_equal(ma[1].batch.column_at(0).as_primitive[DType.int64]().get(0), 12)
    assert_equal(ma[2].batch.column_at(0).as_primitive[DType.int64]().get(0), 14)
    assert_true(ma[2].batch.schema.field_arrow_type(1) == ArrowType.LIST)


def test_a_list_of_strings_is_cut_with_its_strings() raises:
    var lists = List[List[String]]()
    lists.append(["a", "b"])
    lists.append(["c"])
    lists.append(["d", "e", "f"])
    var valid = List[Bool](length=3, fill=True)
    var sb = SchemaBuilder()
    sb.add_field(Field.list_of_string("tags", True))
    var b = RecordBatchBuilder()
    b.add_column(Column.from_list(ListArray.from_string_lists(lists, valid)))
    var ma = split_record_batch(b.build(sb.build()), 2)
    assert_equal(len(ma), 2)
    var first = ma[0].batch.column_at(0).as_list()
    assert_equal(_strings_of(first, 0), "a,b")
    assert_equal(_strings_of(first, 1), "c")
    var second = ma[1].batch.column_at(0).as_list()
    assert_equal(_strings_of(second, 0), "d,e,f")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
