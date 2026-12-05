# =============================================================================
# test_zoned_timestamp_literal_readers.mojo: a zoned TIMESTAMP literal in the
# literal readers of batch_eval
# =============================================================================
#
# A zoned literal (`ScalarValue.ts_tz` set) holds UTC ticks in `ts_micros`, so
# every reader of `ts_micros` reads the same ticks as for the naive literal of
# the same instant. Each test pairs the zoned literal with the naive one and
# with the answer written out.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.boolean_array import BooleanArray
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from batch_eval.eval_predicate import _eval_predicate
from batch_eval.literal_arm_domain import literal_is_readable_by_column
from batch_eval.temporal_literal_value import _temporal_literal_i64
from plan_expr.expr import Expr, BIN_EQ, BIN_GE, BIN_GT
from plan_expr.scalar_value import ScalarValue

comptime _N: Int = 6
# 2028-02-29 00:00:00 UTC, in microseconds.
comptime _MIDNIGHT_US: Int64 = 1_835_395_200_000_000


def _secs() -> List[Int64]:
    """The column's instants in seconds; row 5 is NULL."""
    return [
        Int64(1835352000),  # 2028-02-28 12:00
        Int64(1835395200),  # 2028-02-29 00:00
        Int64(1835416800),  # 2028-02-29 06:00
        Int64(1835481600),  # 2028-03-01 00:00
        Int64(1798761600),  # 2027-01-01 00:00
        Int64(0),
    ]


def _units() -> List[ArrowType]:
    return [
        ArrowType.TIMESTAMP_S,
        ArrowType.TIMESTAMP_MS,
        ArrowType.TIMESTAMP_US,
        ArrowType.TIMESTAMP_NS,
    ]


def _ticks_per_s(at: ArrowType) -> Int64:
    if at == ArrowType.TIMESTAMP_S:
        return 1
    if at == ArrowType.TIMESTAMP_MS:
        return 1_000
    if at == ArrowType.TIMESTAMP_US:
        return 1_000_000
    return 1_000_000_000


def _zoned_batch(at: ArrowType) raises -> RecordBatch:
    """Column `n`, a "UTC"-zoned timestamp of unit `at`."""
    var s = _secs()
    var arr = PrimitiveArray[DType.int64].allocate_nullable(_N)
    for i in range(_N - 1):
        arr.set(i, s[i] * _ticks_per_s(at))
    arr._set_null(_N - 1)
    var sb = SchemaBuilder()
    sb.add_field(Field.timestamp(String("n"), at, String("UTC"), True))
    var rbb = RecordBatchBuilder.with_capacity(1)
    rbb.add_column(Column.from_primitive_with_arrow_type[DType.int64](arr^, at))
    return rbb.build(sb.build())


def _rows(m: BooleanArray) raises -> String:
    var out = String("")
    for i in range(m.length):
        if m.get(i):
            if out.byte_length() > 0:
                out += ","
            out += String(i)
    return out^


def _sel(batch: RecordBatch, op: UInt8, var v: ScalarValue) raises -> String:
    return _rows(
        _eval_predicate(
            Expr.binary(op, Expr.col_ref(String("n")), Expr.literal(v^)), batch
        )
    )


def _zoned() -> ScalarValue:
    return ScalarValue.timestamp_micros_tz(_MIDNIGHT_US, String("UTC"))


def _naive() -> ScalarValue:
    return ScalarValue.timestamp_micros(_MIDNIGHT_US)


def test_a_zoned_literal_compares_against_a_zoned_column_at_every_unit() raises:
    var units = _units()
    for u in range(len(units)):
        var b = _zoned_batch(units[u])
        var name = String(units[u])
        assert_equal(_sel(b, BIN_GT, _zoned()), String("2,3"), name + ": n > zoned")
        assert_equal(_sel(b, BIN_GE, _zoned()), String("1,2,3"), name + ": n >= zoned")
        assert_equal(_sel(b, BIN_EQ, _zoned()), String("1"), name + ": n = zoned")
        assert_equal(
            _sel(b, BIN_GT, _zoned()), _sel(b, BIN_GT, _naive()),
            name + ": the zoned and the naive literal select the same rows",
        )
        assert_equal(_sel(b, BIN_EQ, _zoned()), _sel(b, BIN_EQ, _naive()), name)


def test_a_zoned_literal_is_readable_by_a_timestamp_column_of_every_unit() raises:
    var units = _units()
    for u in range(len(units)):
        assert_true(
            literal_is_readable_by_column(units[u], _zoned(), False),
            String(units[u]) + " reads a zoned literal",
        )
        assert_equal(
            literal_is_readable_by_column(units[u], _zoned(), False),
            literal_is_readable_by_column(units[u], _naive(), False),
            String(units[u]) + ": same answer as for the naive literal",
        )


def test_an_in_list_of_zoned_literals_selects_the_listed_instants() raises:
    var b = _zoned_batch(ArrowType.TIMESTAMP_US)
    var zoned: List[ScalarValue] = [
        ScalarValue.timestamp_micros_tz(Int64(1798761600) * 1_000_000, String("UTC")),
        _zoned(),
    ]
    var naive: List[ScalarValue] = [
        ScalarValue.timestamp_micros(Int64(1798761600) * 1_000_000),
        _naive(),
    ]
    assert_equal(
        _rows(_eval_predicate(Expr.in_list_node(Expr.col_ref(String("n")), zoned^), b)),
        String("1,4"), "n IN (zoned, zoned)",
    )
    assert_equal(
        _rows(_eval_predicate(Expr.in_list_node(Expr.col_ref(String("n")), naive^), b)),
        String("1,4"), "n IN (naive, naive)",
    )


def test_the_comparable_threshold_of_a_zoned_literal_equals_the_naive_one() raises:
    var units = _units()
    for u in range(len(units)):
        var want = Int64(1835395200) * _ticks_per_s(units[u])
        assert_equal(
            Int(_temporal_literal_i64(_zoned(), units[u])), Int(want),
            String(units[u]) + ": zoned threshold",
        )
        assert_equal(
            Int(_temporal_literal_i64(_zoned(), units[u])),
            Int(_temporal_literal_i64(_naive(), units[u])),
            String(units[u]) + ": the same ticks as the naive literal",
        )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
