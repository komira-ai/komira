# =============================================================================
# libkomira's session options: a memory budget, and sessions made and dropped
# =============================================================================
#
# Covers: TPC-H Q6, bound from SQL in this process against a lineitem-shaped
# Parquet file and run by the published libkomira (`komira_plan_stream`) on
# sessions opened with the options under test (`komira_ctx_new_with_options`),
# which no table is registered with. A memory budget of one byte is refused at
# execute; sessions opened and freed repeatedly each answer every run. The
# options refused when a context is made, the footer cache, the phase timers
# and the spill directory are sdk_exec's test_run_plan_context: the C ABI does
# not expose them.
#
# The table is the rows on each side of each of Q6's predicates (the first and
# last day and the days beyond them, the discounts just inside and outside,
# a quantity of 24.00, the smallest price, a NULL price and a NULL discount),
# then rows from a linear congruential generator: shipdates around 1994,
# quantities, prices and discounts in cents as DECIMAL(15, 2), with a NULL
# discount every 37th generated row and a NULL price every 53rd. The expected
# revenue is computed here from the rows, never from the engine.
#
# What each test proves:
#   * test_a_tiny_memory_budget_is_refused_at_execute: on a session whose
#     budget is 1 byte, Q6 is refused at step `execute` with a message that
#     starts `execute: [Processor] MEMORY_BUDGET_EXCEEDED: ` and reads
#     "was denied".
#   * test_contexts_can_be_created_and_dropped_repeatedly: six sessions, each
#     running Q6 three times, then dropped; every run answers one
#     DECIMAL(38, 4) `revenue` row equal to the revenue computed here, so each
#     session returns what a run took before the next run.
#   * test_a_wrong_library_fails_every_check: each test above fails on
#     the wrong-row stand-in, once answering every call and once refusing it.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.decimal_array import Decimal128Array
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from bench_corpus.catalog import find_query
from komira_so_door import LIBKOMIRA, REFUSED_AT_EXECUTE, Check, require_each_fails
from komira_sql_door import SqlDoor, only_batch, open_sql_door
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from runtime_paths import test_tmpdir
from scalar_arithmetic.decimal_arith import I128

comptime _ROWS = 250
"""The generated rows of the table of test_contexts_can_be_created_and_dropped_repeatedly."""
comptime _Q6_DATE_FROM = 8766
"""1994-01-01, Q6's first shipdate, as days since the epoch."""
comptime _Q6_DATE_TO = 9131
"""1995-01-01, the first shipdate after Q6's range."""


def _i128(v: Int) -> I128:
    return Scalar[DType.int64](v).cast[DType.int128]()


struct _Lineitem(Movable):
    """The rows of the table, one list a column; money in cents."""

    var shipdate: List[Int]
    var quantity: List[Int]
    var price: List[Int]
    var discount: List[Int]
    var discount_null: List[Bool]
    var price_null: List[Bool]

    def __init__(out self, random_rows: Int):
        """The boundary rows, then `random_rows` generated ones."""
        self.shipdate = List[Int]()
        self.quantity = List[Int]()
        self.price = List[Int]()
        self.discount = List[Int]()
        self.discount_null = List[Bool]()
        self.price_null = List[Bool]()
        #         shipdate            quantity  price    discount
        self._add(_Q6_DATE_FROM, 2399, 100000, 5)  # first day, lowest discount: in
        self._add(_Q6_DATE_TO - 1, 100, 234567, 7)  # last day, highest discount: in
        self._add(_Q6_DATE_FROM - 1, 1000, 100000, 6)  # a day too early
        self._add(_Q6_DATE_TO, 1000, 100000, 6)  # the exclusive end date
        self._add(_Q6_DATE_FROM + 10, 1000, 100000, 4)  # discount just below
        self._add(_Q6_DATE_FROM + 10, 1000, 100000, 8)  # discount just above
        self._add(_Q6_DATE_FROM + 10, 2400, 100000, 6)  # 24.00 is not below 24
        self._add(_Q6_DATE_FROM + 20, 1, 5, 6)  # smallest quantity and price: in
        self._add(_Q6_DATE_FROM + 200, 2300, 1234567, 6)  # an ordinary row: in
        self._add(_Q6_DATE_FROM + 30, 1000, 0, 6, price_null=True)  # price NULL
        self._add(_Q6_DATE_FROM + 30, 1000, 100000, 0, discount_null=True)
        var x = 12345
        for i in range(random_rows):
            x = (x * 1103515245 + 12345) % 2147483648
            var a = x // 65536
            x = (x * 1103515245 + 12345) % 2147483648
            var b = x // 65536
            x = (x * 1103515245 + 12345) % 2147483648
            var c = x // 65536
            self._add(
                8400 + a % 1000,
                100 * (1 + b % 50) - (c % 2),
                90000 + (a * 7919 + c * 104729) % 9000000,
                b % 12,
                discount_null=(i % 37 == 36),
                price_null=(i % 53 == 52),
            )

    def _add(
        mut self,
        shipdate: Int,
        quantity: Int,
        price: Int,
        discount: Int,
        discount_null: Bool = False,
        price_null: Bool = False,
    ):
        self.shipdate.append(shipdate)
        self.quantity.append(quantity)
        self.price.append(price)
        self.discount.append(discount)
        self.discount_null.append(discount_null)
        self.price_null.append(price_null)

    def rows(self) -> Int:
        return len(self.shipdate)

    def revenue(self) -> Int:
        """Q6 row by row: a NULL discount leaves the row out, a NULL price
        leaves the product NULL, which SUM skips."""
        var sum = 0
        for r in range(self.rows()):
            if self.discount_null[r] or self.price_null[r]:
                continue
            if (
                self.shipdate[r] >= _Q6_DATE_FROM
                and self.shipdate[r] < _Q6_DATE_TO
                and self.discount[r] >= 5
                and self.discount[r] <= 7
                and self.quantity[r] < 2400
            ):
                sum += self.price[r] * self.discount[r]
        return sum

    def write(self, name: String) raises -> String:
        """The table as a Parquet file of row groups of 100 rows, at a path
        of this test's scratch directory named after `name`."""
        var n = self.rows()
        var key = PrimitiveArray[DType.int64].allocate(n)
        var qty = Decimal128Array.allocate_nullable(n, 15, 2)
        var price = Decimal128Array.allocate_nullable(n, 15, 2)
        var disc = Decimal128Array.allocate_nullable(n, 15, 2)
        var day = PrimitiveArray[DType.int32].allocate(n)
        for r in range(n):
            key.set(r, Int64(r))
            qty.set_i128(r, _i128(self.quantity[r]))
            if self.price_null[r]:
                price.set_null(r)
            else:
                price.set_i128(r, _i128(self.price[r]))
            if self.discount_null[r]:
                disc.set_null(r)
            else:
                disc.set_i128(r, _i128(self.discount[r]))
            day.set(r, Int32(self.shipdate[r]))
        var sb = SchemaBuilder()
        var builder = RecordBatchBuilder()
        sb.add_field(Field("l_orderkey", ArrowType.INT64, False))
        builder.add_column(Column.from_primitive[DType.int64](key^))
        sb.add_field(Field.decimal128("l_quantity", 15, 2, True))
        builder.add_column(Column.from_decimal128(qty^))
        sb.add_field(Field.decimal128("l_extendedprice", 15, 2, True))
        builder.add_column(Column.from_decimal128(price^))
        sb.add_field(Field.decimal128("l_discount", 15, 2, True))
        builder.add_column(Column.from_decimal128(disc^))
        sb.add_field(Field("l_shipdate", ArrowType.DATE32, False))
        builder.add_column(
            Column.from_primitive_with_arrow_type[DType.int32](
                day^, ArrowType.DATE32
            )
        )
        var bytes = write_record_batch_to_parquet_bytes(
            builder.build(sb.build()), max_rows_per_rg=100
        )
        var path = test_tmpdir() + "/run_plan_context_" + name + ".parquet"
        var fh = open(path, "w")
        fh.write_bytes(Span(bytes))
        fh^.close()
        return path^


def _q6() raises -> String:
    return find_query(String("tpch/q6")).text


def _a_tiny_memory_budget_is_refused_at_execute(library: Int) raises:
    var path = _Lineitem(100).write("budget")
    var door = open_sql_door(library, workers=2, memory_budget_bytes=1)
    door.register_parquet("lineitem", path)
    var refusal = door.refusal(door.bind(_q6()))
    assert_equal(refusal.step, REFUSED_AT_EXECUTE, refusal.message)
    assert_true(refusal.message.find("was denied").or_else(-1) >= 0, refusal.message)
    assert_true(
        refusal.message.startswith("execute: [Processor] MEMORY_BUDGET_EXCEEDED: "),
        refusal.message,
    )


def _expect_revenue(mut door: SqlDoor, want: Int) raises:
    var batch = only_batch(door.run(door.bind(_q6())))
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.num_columns(), 1)
    assert_equal(batch.schema.field_name(0), "revenue")
    ref col = batch.column_at(0)
    assert_equal(col.decimal_precision(), 38)
    assert_equal(col.decimal_scale(), 4)
    assert_false(col.is_null_at(0))
    assert_true(
        col.as_decimal128().get_i128(0) == _i128(want),
        "revenue differs from the one computed from the rows",
    )


def _contexts_can_be_created_and_dropped_repeatedly(library: Int) raises:
    var table = _Lineitem(_ROWS)
    var want = table.revenue()
    assert_true(want > 0, "no row of the table is in Q6's range")
    var path = table.write("cycles")
    for _ in range(6):
        var door = open_sql_door(library, workers=2)
        door.register_parquet("lineitem", path)
        for _ in range(3):
            _expect_revenue(door, want)


def test_a_tiny_memory_budget_is_refused_at_execute() raises:
    _a_tiny_memory_budget_is_refused_at_execute(LIBKOMIRA)


def test_contexts_can_be_created_and_dropped_repeatedly() raises:
    _contexts_can_be_created_and_dropped_repeatedly(LIBKOMIRA)


def test_a_wrong_library_fails_every_check() raises:
    var names = List[String]()
    var checks = List[Check]()
    names.append("a_tiny_memory_budget_is_refused_at_execute")
    checks.append(_a_tiny_memory_budget_is_refused_at_execute)
    names.append("contexts_can_be_created_and_dropped_repeatedly")
    checks.append(_contexts_can_be_created_and_dropped_repeatedly)
    require_each_fails(names, checks)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
