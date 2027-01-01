# komira_register_arrow_stream on libkomira: a table already in memory (what
# the call drains from an Arrow C stream) bound into a session as a table that
# SQL on the session reads by name.
#
# Each test runs on one session of the published libkomira, hands it the rows as
# an Arrow C stream (`SoSession.register_arrow`), and reads the answers of
# komira_sql_stream as arrow Tables. A refusal is status -3 at step bind, its
# message komira_last_error's text and its code the word that text leads with
# (`SoRefusal`).
#
# What each test proves (each through libkomira):
#   * test_registered_table_answers_a_scan_a_filter_and_an_aggregate: a
#     registered table of two chunks answers a scan, a sort, a filter on a
#     number and on a string, and a grouped aggregate with its own rows, under
#     its name in any case.
#   * test_registered_table_joins_a_registered_csv: it joins a registered CSV
#     file (an inner join with an aggregate, and a left join that keeps the
#     CSV row with no match).
#   * test_a_table_of_no_chunk_keeps_its_schema_and_has_no_row: a table of no
#     chunk keeps its schema, counts no row and joins to no row.
#   * test_a_second_registration_replaces_the_table_of_its_name: a second
#     registration of a name replaces the table of that name, whether the
#     first was registered from memory or from a CSV file, while register_csv
#     still refuses a name the in-memory table holds
#     (TABLE_ALREADY_REGISTERED) and the table keeps answering.
#   * test_a_replaced_parquet_table_leaves_the_other_parquet_tables_answering:
#     the replacement of a Parquet table by an in-memory one leaves the
#     session's other Parquet table answering.
#   * test_a_nested_column_is_refused_and_the_table_of_its_name_stays: a column
#     of a nested type, or a sparse or dense union, is refused as
#     TABLE_TYPE_UNSUPPORTED word for word, the table already under the name
#     keeps answering, and a union registers nothing (a query of its name is
#     refused at bind as an unknown table).
#   * test_an_empty_name_is_refused: an empty name is refused as
#     TABLE_NAME_EMPTY by register_arrow_stream and by register_csv (the call
#     that shares its name check), and a name that is not empty is taken.
#
# A nested or union table is sent as one chunk of one row: the stream exports
# a nested column's child types from a chunk, so a table of no chunk cannot
# carry one. The library reads the whole stream before it refuses the type.
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.list_array import ListArray
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.string_array import StringArray
from arrow.table import Table
from arrow.union_array import UnionArray
from komira_so_door import SoRefusal
from komira_so_session import COMMA, SoSession
from runtime_paths import test_tmpdir

comptime PARQUET = "two_columns.parquet"

comptime PEOPLE = "id,name,score\n1,ann,10\n2,bob,20\n3,cy,30\n"

# The values of src/so/abi/komira.tsv.
comptime KOMIRA_ERR_ENGINE = -3
comptime KOMIRA_STEP_BIND = 2
# The code text the library gives a column type it does not register.
comptime TABLE_TYPE_UNSUPPORTED = "TABLE_TYPE_UNSUPPORTED"


def _write(name: String, text: String) raises -> String:
    var path = test_tmpdir() + "/" + name
    with open(path, "w") as f:
        f.write(text)
    return path^


def _orders_schema() -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field(String("pid"), ArrowType.INT64, False))
    sb.add_field(Field(String("amount"), ArrowType.INT64, False))
    sb.add_field(Field(String("note"), ArrowType.STRING, False))
    return sb.build()


def _chunk(pids: List[Int64], amounts: List[Int64], notes: List[String]) raises -> RecordBatch:
    var b = RecordBatchBuilder.with_capacity(3)
    b.add_column(Column.from_primitive(PrimitiveArray[DType.int64].from_list(pids)))
    b.add_column(Column.from_primitive(PrimitiveArray[DType.int64].from_list(amounts)))
    b.add_column(Column.from_string(StringArray.from_strings(notes)))
    return b.build(_orders_schema())


def _orders() raises -> Table:
    """Two chunks: (1, 10, 'a'), (2, 20, 'b'), then (1, 30, 'c')."""
    var chunks = List[RecordBatch]()
    chunks.append(_chunk([Int64(1), Int64(2)], [Int64(10), Int64(20)], [String("a"), String("b")]))
    chunks.append(_chunk([Int64(1)], [Int64(30)], [String("c")]))
    return Table.from_chunks(chunks^, _orders_schema())


def _one_order() raises -> Table:
    """One chunk of one row: (3, 99, 'z')."""
    return Table.from_batch(_chunk([Int64(3)], [Int64(99)], [String("z")]))


def _nested_table() raises -> Table:
    """One chunk of one row: pid 1 and a LIST<INT64> column `l` holding [1]."""
    var sb = SchemaBuilder()
    sb.add_field(Field(String("pid"), ArrowType.INT64, False))
    sb.add_field(Field.list_of("l", ArrowType.INT64, nullable=True))
    var lists = List[List[Int]]()
    lists.append([1])
    var b = RecordBatchBuilder.with_capacity(2)
    b.add_column(Column.from_primitive(PrimitiveArray[DType.int64].from_list([Int64(1)])))
    b.add_column(ListArray.from_int_lists(lists).to_column())
    return Table.from_batch(b.build(sb.build()))


def _union_table(mode: ArrowType) raises -> Table:
    """One chunk of one row: a column `u` of the union `mode` over an INT64
    and a STRING child, holding the INT64 5."""
    var ids: List[Int] = [0, 1]
    var types: List[Int8] = [Int8(0)]
    var ints = Column.from_primitive(PrimitiveArray[DType.int64].from_list([Int64(5)]))
    var strs = Column.from_string(StringArray.from_strings([String("x")]))
    var sb = SchemaBuilder()
    sb.add_field(Field.union(String("u"), mode, ids.copy(), False))
    var b = RecordBatchBuilder.with_capacity(1)
    if mode == ArrowType.UNION_SPARSE:
        b.add_column(Column.from_union(UnionArray.sparse_from_children_2(ids, types, ints^, strs^)))
    else:
        var offsets: List[Int32] = [Int32(0)]
        b.add_column(Column.from_union(UnionArray.dense_from_children_2(ids, types, offsets, ints^, strs^)))
    return Table.from_batch(b.build(sb.build()))


def _people(mut s: SoSession, name: String) raises:
    s.register_csv(name, _write(String("people.csv"), String(PEOPLE)), COMMA, True, False)


def _ints(result: Table, column: Int = 0) raises -> List[Int64]:
    """Column `column` of `result`, as int64 values."""
    var out = List[Int64]()
    for i in range(result.num_rows()):
        out.append(result.value_i64(column, i))
    return out^


def _assert_ints(got: List[Int64], want: List[Int64]) raises:
    assert_equal(len(got), len(want))
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def _assert_bind_refusal(refusal: SoRefusal, message: String, code: String) raises:
    """`refusal` is status -3 at step bind with exactly `message` and `code`."""
    assert_equal(refusal.message, message)
    assert_equal(refusal.status, KOMIRA_ERR_ENGINE)
    assert_equal(refusal.step, KOMIRA_STEP_BIND)
    assert_equal(refusal.code, code)


def _assert_unknown_table(mut s: SoSession, name: String) raises:
    """A query of `name` is refused at bind: the session holds no such table."""
    _assert_bind_refusal(
        s.sql_refusal(String("select count(*) from ") + name),
        String("bind: SQL bind error: unknown table '") + name + "'",
        String("SQL_BIND_ERROR"),
    )


def test_registered_table_answers_a_scan_a_filter_and_an_aggregate() raises:
    var s = SoSession.open()
    s.register_arrow(String("Orders"), _orders())
    _assert_ints(_ints(s.sql(String("select count(*) from orders"))), [Int64(3)])
    var scan = s.sql(String("select pid, amount from ORDERS order by amount"))
    assert_equal(scan.schema().field_name(0), String("pid"))
    assert_equal(scan.schema().field_name(1), String("amount"))
    _assert_ints(_ints(scan), [Int64(1), Int64(2), Int64(1)])
    _assert_ints(_ints(scan, 1), [Int64(10), Int64(20), Int64(30)])
    var kept = s.sql(String("select amount from orders where amount > 15 order by amount"))
    _assert_ints(_ints(kept), [Int64(20), Int64(30)])
    var b = s.sql(String("select amount from orders where note = 'b'"))
    _assert_ints(_ints(b), [Int64(20)])
    var grouped = s.sql(
        String("select pid, count(*) as n, max(amount) as top from orders group by pid order by pid")
    )
    _assert_ints(_ints(grouped), [Int64(1), Int64(2)])
    _assert_ints(_ints(grouped, 1), [Int64(2), Int64(1)])
    _assert_ints(_ints(grouped, 2), [Int64(30), Int64(20)])
    var notes = s.sql(String("select note from orders order by amount desc"))
    assert_equal(notes.value_str(0, 0), String("c"))


def test_registered_table_joins_a_registered_csv() raises:
    var s = SoSession.open()
    s.register_arrow(String("orders"), _orders())
    _people(s, String("people"))
    var inner = s.sql(
        String(
            "select p.id, count(*) as n, max(o.amount) as top from orders o"
            " join people p on o.pid = p.id group by p.id order by p.id"
        )
    )
    _assert_ints(_ints(inner), [Int64(1), Int64(2)])
    _assert_ints(_ints(inner, 1), [Int64(2), Int64(1)])
    _assert_ints(_ints(inner, 2), [Int64(30), Int64(20)])
    var left = s.sql(
        String(
            "select p.id, count(o.pid) as n from people p left join orders o"
            " on o.pid = p.id group by p.id order by p.id"
        )
    )
    _assert_ints(_ints(left), [Int64(1), Int64(2), Int64(3)])
    _assert_ints(_ints(left, 1), [Int64(2), Int64(1), Int64(0)])


def test_a_table_of_no_chunk_keeps_its_schema_and_has_no_row() raises:
    var s = SoSession.open()
    s.register_arrow(String("empty_orders"), Table.from_chunks(List[RecordBatch](), _orders_schema()))
    _people(s, String("people"))
    _assert_ints(_ints(s.sql(String("select count(*) from empty_orders"))), [Int64(0)])
    var cols = s.sql(String("select pid, note from empty_orders"))
    assert_equal(cols.schema().num_columns(), 2)
    assert_equal(cols.schema().field_name(1), String("note"))
    assert_true(cols.schema().field_arrow_type(1) == ArrowType.STRING)
    assert_equal(cols.num_rows(), 0)
    var joined = s.sql(String("select count(*) from empty_orders n join people p on n.pid = p.id"))
    _assert_ints(_ints(joined), [Int64(0)])


def test_a_second_registration_replaces_the_table_of_its_name() raises:
    var s = SoSession.open()
    s.register_arrow(String("orders"), _orders())
    s.register_arrow(String("ORDERS"), _one_order())
    _assert_ints(_ints(s.sql(String("select amount from orders"))), [Int64(99)])
    _people(s, String("people"))
    s.register_arrow(String("People"), _orders())
    _assert_ints(_ints(s.sql(String("select count(*) from people"))), [Int64(3)])
    var taken = String("TABLE_ALREADY_REGISTERED: the session already has a table named 'orders'")
    _assert_bind_refusal(
        s.register_csv_refusal(
            String("orders"), _write(String("people.csv"), String(PEOPLE)), COMMA, True, False
        ),
        taken,
        String("TABLE_ALREADY_REGISTERED"),
    )
    _assert_ints(_ints(s.sql(String("select amount from orders"))), [Int64(99)])


def test_a_replaced_parquet_table_leaves_the_other_parquet_tables_answering() raises:
    var s = SoSession.open()
    s.register_parquet(String("two"), String(PARQUET))
    s.register_parquet(String("other"), String(PARQUET))
    s.register_arrow(String("Two"), _orders())
    _assert_ints(_ints(s.sql(String("select count(*) from two"))), [Int64(3)])
    # A Parquet scan is lowered with the session's list of Parquet tables; an
    # entry left for the replaced name would be read as a Parquet table and
    # fail this query.
    _assert_ints(_ints(s.sql(String("select count(*) from other"))), [Int64(0)])


def test_a_nested_column_is_refused_and_the_table_of_its_name_stays() raises:
    var s = SoSession.open()
    s.register_arrow(String("orders"), _orders())
    _assert_bind_refusal(
        s.register_arrow_refusal(String("orders"), _nested_table()),
        String(TABLE_TYPE_UNSUPPORTED)
        + ": column 'l' has type "
        + String(ArrowType.LIST)
        + "; only flat columns are registered",
        String(TABLE_TYPE_UNSUPPORTED),
    )
    _assert_ints(_ints(s.sql(String("select count(*) from orders"))), [Int64(3)])
    # A union, sparse or dense, is refused the same way.
    for mode in [ArrowType.UNION_SPARSE, ArrowType.UNION_DENSE]:
        _assert_bind_refusal(
            s.register_arrow_refusal(String("u"), _union_table(mode)),
            String(TABLE_TYPE_UNSUPPORTED)
            + ": column 'u' has type "
            + String(mode)
            + "; only flat columns are registered",
            String(TABLE_TYPE_UNSUPPORTED),
        )
    _assert_unknown_table(s, String("u"))


def test_an_empty_name_is_refused() raises:
    var s = SoSession.open()
    var empty = String("TABLE_NAME_EMPTY: a table name must not be empty")
    _assert_bind_refusal(s.register_arrow_refusal(String(""), _orders()), empty, String("TABLE_NAME_EMPTY"))
    # register_csv checks the name with the same function.
    _assert_bind_refusal(
        s.register_csv_refusal(String(""), _write(String("people.csv"), String(PEOPLE)), COMMA, True, False),
        empty,
        String("TABLE_NAME_EMPTY"),
    )
    s.register_arrow(String("t"), _orders())
    _assert_ints(_ints(s.sql(String("select count(*) from t"))), [Int64(3)])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
