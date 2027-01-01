# =============================================================================
# QUANTILE_CONT by each interpolation method in the aggregation sinks
# =============================================================================
#
# A QUANTILE_CONT whose third argument is a string constant naming one of
# polars' methods, "nearest", "lower", "higher" or "midpoint", answers by it;
# with no third argument it is linear (DuckDB's quantile_cont, held by
# test_sink_stat_agg). The expected answers are polars' rule worked by hand:
# over the n values that are not NULL, sorted, the index is RN = (n - 1) * q;
# nearest takes the value at RN rounded half away from zero, lower the value
# at floor(RN), higher the value at ceil(RN), midpoint the mean of those two
# (the value itself when RN is whole), linear interpolates between them.
#
# The rows: an INT64 key `k`, the same key as a STRING `s` ("g<k>"), and an
# INT64 value `x`:
#
#   k = 1   3 NULL 1 3 8 6     sorted 1 3 3 6 8
#   k = 2   5 NULL 2           sorted 2 5
#   k = 3   NULL               no value: NULL
#   k = 4   7                  one value
#
# and over every row x is 1 2 3 3 5 6 7 8. Each run folds the five methods at
# the fractions 0, 0.375, 0.625 and 1: the index falls on a tie (k = 1 at
# 0.375, RN 1.5 between 3 and 3), half way between two values (k = 1 at
# 0.625, RN 2.5: nearest rounds up to 6, where rounding to even would give 3),
# between two values off the half (every row at 0.625, RN 4.375) and on a
# value (every row at 0.375, RN 2.625 between 3 and 3). What the tests prove:
#
#   * Each method's answers in the ungrouped sink, on one, two and three
#     workers (the values of every worker merged before the answer).
#   * Each method's answers per group in the fixed-width and the string-keyed
#     grouped sinks, on one and three workers: a group of one value is that
#     value and a group of only NULLs is NULL under every method.
#   * NaN sorts above every value and is counted, as for linear: an index on
#     or past it picks NaN, and a midpoint beside it is NaN.
#   * `quantile_pick` by QUANTILE_LINEAR is `quantile_cont`; over one value
#     every method is that value.
#   * Refused by name when the sink is built: a third argument that is not a
#     constant, not a string, or not one of the four names ("linear" and a
#     name in another case included), a fourth argument, and a third without
#     a fraction or without a value.

from std.math import isnan, nan
from std.testing import (
    TestSuite,
    assert_equal,
    assert_true,
)

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.column_builder import ColumnBuilder
from arrow.schema import (
    Field,
    RecordBatch,
    RecordBatchBuilder,
    Schema,
    SchemaBuilder,
)
from arrow.string_array import StringArray
from containers.slab import Slab
from morsel.morsel import Morsel
from morsel.pipeline_execution import PipelineExecution
from physical_plan.physical_plan import KEY_DTYPE_I64
from pipeline_exec.agg_values import (
    QUANTILE_HIGHER,
    QUANTILE_LINEAR,
    QUANTILE_LOWER,
    QUANTILE_MIDPOINT,
    QUANTILE_NEAREST,
    quantile_cont,
    quantile_pick,
)
from pipeline_exec.plan_harness import (
    grouped_agg_data,
    ungrouped_agg_data,
)
from pipeline_exec.segment_pool import SegmentPool
from pipeline_exec.sink_agg import AggSink
from pipeline_exec.sink_group_agg import GroupAggSink
from pipeline_exec.sink_string_group_agg import StringGroupAggSink
from plan_expr.agg_expr import (
    AGG_QUANTILE_CONT,
    AggExpr,
)
from plan_expr.expr import Expr
from plan_expr.scalar_value import ScalarValue

comptime N_QS = 4
comptime N_METHODS = 5
comptime N_AGGS = N_QS * N_METHODS
comptime NULL_ROW = -1


def _qs() -> List[Float64]:
    return [0.0, 0.375, 0.625, 1.0]


def _methods() -> List[String]:
    """The five methods, in the order of the aggregates and of `_want`;
    "linear" is a QUANTILE_CONT with no third argument."""
    return [
        String("nearest"),
        String("lower"),
        String("higher"),
        String("midpoint"),
        String("linear"),
    ]


def _quantile(q: Float64, method: String) -> AggExpr:
    var agg = AggExpr(
        AGG_QUANTILE_CONT,
        Optional(Expr.col_ref("x")),
        Optional(Expr.literal(ScalarValue.from_float(q))),
        None,
    )
    if method != "linear":
        agg.child2 = Optional(Expr.literal(ScalarValue.from_string(method)))
    return agg^


def _every() -> Slab[AggExpr]:
    """Aggregate m * N_QS + i: method m of `_methods` at fraction i of
    `_qs`."""
    var aggs = Slab[AggExpr]()
    for m in _methods():
        for q in _qs():
            aggs.append(_quantile(q, m))
    return aggs^


def _want(key: Int) -> List[String]:
    """polars' answers, one line per method in the order of `_methods`, one
    number per fraction of `_qs`: over every row for `key` NULL_ROW, else for
    the group `key`; NULL for the group with no value."""
    if key == NULL_ROW:
        return [
            String("1 3 5 8"),
            String("1 3 5 8"),
            String("1 3 6 8"),
            String("1 3 5.5 8"),
            String("1 3 5.375 8"),
        ]
    if key == 1:
        return [
            String("1 3 6 8"),
            String("1 3 3 8"),
            String("1 3 6 8"),
            String("1 3 4.5 8"),
            String("1 3 4.5 8"),
        ]
    if key == 2:
        return [
            String("2 2 5 5"),
            String("2 2 2 5"),
            String("2 5 5 5"),
            String("2 3.5 3.5 5"),
            String("2 3.125 3.875 5"),
        ]
    if key == 3:
        var none = List[String]()
        for _ in range(N_METHODS):
            none.append(String("NULL NULL NULL NULL"))
        return none^
    var seven = List[String]()
    for _ in range(N_METHODS):
        seven.append(String("7 7 7 7"))
    return seven^


# --- the rows -----------------------------------------------------------------


def _keys_of_rows() -> List[Int]:
    return [1, 1, 1, 1, 1, 1, 2, 2, 2, 3, 4]


def _values_of_rows() -> List[Optional[Int]]:
    var out = List[Optional[Int]]()
    for v in [3, -1, 1, 3, 8, 6, 5, -1, 2, -1, 7]:
        out.append(Optional[Int](v) if v >= 0 else Optional[Int](None))
    return out^


def _batch(start: Int, end: Int) raises -> RecordBatch:
    """Rows `start` to `end`: `k`, `s` and `x`."""
    var keys = _keys_of_rows()
    var vals = _values_of_rows()
    var kc = ColumnBuilder[DType.int64].with_capacity(end - start)
    var xc = ColumnBuilder[DType.int64].with_capacity(end - start)
    var strs = List[String]()
    var valid = List[Bool]()
    for i in range(start, end):
        kc.append(Int64(keys[i]))
        strs.append("g" + String(keys[i]))
        valid.append(True)
        if vals[i]:
            xc.append(Int64(vals[i].value()))
        else:
            xc.append_null()
    var sb = SchemaBuilder()
    var rb = RecordBatchBuilder()
    sb.add_field(Field("k", ArrowType.INT64, True))
    rb.add_column(kc^.materialize())
    sb.add_field(Field("s", ArrowType.STRING, True))
    rb.add_column(
        Column.from_string(StringArray.from_strings_with_validity(strs, valid))
    )
    sb.add_field(Field("x", ArrowType.INT64, True))
    rb.add_column(xc^.materialize())
    return rb.build(sb.build())


def _schema(key: ArrowType, keyed: Bool, n: Int = N_AGGS) raises -> Schema:
    var sb = SchemaBuilder()
    if keyed:
        sb.add_field(Field("key", key, True))
    for i in range(n):
        sb.add_field(Field("a" + String(i), ArrowType.FLOAT64, True))
    return sb.build()


def _keys(col: String) -> Slab[Expr]:
    var keys = Slab[Expr]()
    keys.append(Expr.col_ref(col))
    return keys^


comptime _ROWS = 11
comptime _MORSEL = 3


def _ungrouped(workers: Int) raises -> RecordBatch:
    var sink = AggSink(
        ungrouped_agg_data(_every(), _schema(ArrowType.INT64, False)),
        SegmentPool(),
        0,
    )
    sink.resize_worker_state(workers)
    var m = 0
    var start = 0
    while start < _ROWS:
        var end = min(start + _MORSEL, _ROWS)
        sink.consume(m % workers, Morsel(_batch(start, end), m, m, 0))
        start = end
        m += 1
    var pipeline = PipelineExecution(workers, 0)
    sink.combine(pipeline)
    sink.finalize()
    return sink.take_output()


def _fixed(workers: Int) raises -> RecordBatch:
    var sink = GroupAggSink(
        grouped_agg_data(_keys("k"), _every(), _schema(ArrowType.INT64, True)),
        KEY_DTYPE_I64,
        SegmentPool(),
        0,
    )
    sink.resize_worker_state(workers)
    var m = 0
    var start = 0
    while start < _ROWS:
        var end = min(start + _MORSEL, _ROWS)
        sink.consume(m % workers, Morsel(_batch(start, end), m, m, 0))
        start = end
        m += 1
    var pipeline = PipelineExecution(workers, 0)
    sink.combine(pipeline)
    sink.finalize()
    return sink.take_output()


def _string(workers: Int) raises -> RecordBatch:
    var sink = StringGroupAggSink(
        grouped_agg_data(
            _keys("s"), _every(), _schema(ArrowType.STRING, True)
        ),
        False,
        SegmentPool(),
        0,
    )
    sink.resize_worker_state(workers)
    var m = 0
    var start = 0
    while start < _ROWS:
        var end = min(start + _MORSEL, _ROWS)
        sink.consume(m % workers, Morsel(_batch(start, end), m, m, 0))
        start = end
        m += 1
    var pipeline = PipelineExecution(workers, 0)
    sink.combine(pipeline)
    sink.finalize()
    return sink.take_output()


# --- reading the answers --------------------------------------------------------


def _cell(ref out: RecordBatch, col: Int, row: Int) raises -> String:
    if out.column_at(col).is_null_at(row):
        return String("NULL")
    return String(out.column_at(col).as_primitive[DType.float64]().get(row))


def _check_row(
    ref out: RecordBatch, row: Int, first: Int, key: Int, what: String
) raises:
    """Row `row` of `out`, its aggregates from column `first`, holds
    `_want(key)`."""
    var want = _want(key)
    var methods = _methods()
    for m in range(N_METHODS):
        var w = want[m].split(" ")
        for i in range(N_QS):
            var label = (
                what + ", " + methods[m] + " at q" + String(i)
            )
            var got = _cell(out, first + m * N_QS + i, row)
            if String(w[i]) == "NULL":
                assert_equal(got, "NULL", label)
            else:
                assert_true(got != "NULL", label + " is NULL")
                assert_equal(atof(got), atof(String(w[i])), label)


def _check_groups(ref out: RecordBatch, strings: Bool, what: String) raises:
    assert_equal(out.num_rows(), 4, what + ": groups")
    for row in range(out.num_rows()):
        var key = 0
        if strings:
            var s = String(out.column_at(0).as_string().get(row))
            for k in range(1, 5):
                if s == "g" + String(k):
                    key = k
        else:
            key = Int(out.column_at(0).as_primitive[DType.int64]().get(row))
        _check_row(out, row, 1, key, what + ", key " + String(key))


# --- the tests ----------------------------------------------------------------


def test_each_method_in_the_ungrouped_sink() raises:
    for workers in [1, 2, 3]:
        var out = _ungrouped(workers)
        assert_equal(out.num_rows(), 1)
        _check_row(out, 0, 0, NULL_ROW, String(workers) + " workers")


def test_each_method_per_group_on_fixed_width_keys() raises:
    for workers in [1, 3]:
        _check_groups(_fixed(workers), False, "INT64 key, " + String(workers))


def test_each_method_per_group_on_string_keys() raises:
    for workers in [1, 3]:
        _check_groups(_string(workers), True, "STRING key, " + String(workers))


def _with_nan() -> List[Float64]:
    # 1, 2, 3 and a NaN, which sorts above them: index 3.
    return [1.0, nan[DType.float64](), 3.0, 2.0]


def test_nan_sorts_above_every_value_for_each_method() raises:
    # q = 0.5: RN 1.5, between 2 and 3.
    assert_equal(quantile_pick(_with_nan(), 0.5, QUANTILE_NEAREST), 3.0)
    assert_equal(quantile_pick(_with_nan(), 0.5, QUANTILE_LOWER), 2.0)
    assert_equal(quantile_pick(_with_nan(), 0.5, QUANTILE_HIGHER), 3.0)
    assert_equal(quantile_pick(_with_nan(), 0.5, QUANTILE_MIDPOINT), 2.5)
    # q = 0.75: RN 2.25, between 3 and the NaN.
    assert_equal(quantile_pick(_with_nan(), 0.75, QUANTILE_NEAREST), 3.0)
    assert_equal(quantile_pick(_with_nan(), 0.75, QUANTILE_LOWER), 3.0)
    assert_true(isnan(quantile_pick(_with_nan(), 0.75, QUANTILE_HIGHER)))
    assert_true(isnan(quantile_pick(_with_nan(), 0.75, QUANTILE_MIDPOINT)))
    # q = 1: RN 3, the NaN itself.
    for method in [QUANTILE_NEAREST, QUANTILE_LOWER, QUANTILE_HIGHER]:
        assert_true(isnan(quantile_pick(_with_nan(), 1.0, method)))
    assert_true(isnan(quantile_pick(_with_nan(), 1.0, QUANTILE_MIDPOINT)))


def test_linear_is_quantile_cont_and_one_value_is_itself() raises:
    var values: List[Float64] = [50.0, 10.0, 30.0, 20.0, 20.0]
    for q in [0.0, 0.25, 0.3, 0.875, 1.0]:
        assert_equal(
            quantile_pick(values.copy(), q, QUANTILE_LINEAR),
            quantile_cont(values.copy(), q),
        )
    var methods: List[UInt8] = [
        QUANTILE_NEAREST,
        QUANTILE_LOWER,
        QUANTILE_HIGHER,
        QUANTILE_MIDPOINT,
        QUANTILE_LINEAR,
    ]
    for method in methods:
        for q in [0.0, 0.5, 1.0]:
            var one: List[Float64] = [-2.5]
            assert_equal(quantile_pick(one^, q, method), -2.5)


def _built_with(var agg: AggExpr) -> String:
    var aggs = Slab[AggExpr]()
    aggs.append(agg^)
    try:
        _ = AggSink(
            ungrouped_agg_data(aggs^, _schema(ArrowType.INT64, False, 1)),
            SegmentPool(),
            0,
        )
    except e:
        return String(e)
    return String("")


def test_what_the_sink_refuses_when_it_is_built() raises:
    var where_ = String(
        "pipeline_exec: the aggregation sink of segment 0: QUANTILE_CONT"
        " (output column 0)"
    )
    var not_a_method = (
        where_
        + " takes its interpolation method as a constant string:"
        ' "nearest", "lower", "higher" or "midpoint" (linear has none)'
    )
    var not_a_string = _quantile(0.5, "nearest")
    not_a_string.child2 = Optional(Expr.literal(ScalarValue.from_int(1)))
    assert_equal(_built_with(not_a_string^), not_a_method)
    var not_a_constant = _quantile(0.5, "nearest")
    not_a_constant.child2 = Optional(Expr.col_ref("x"))
    assert_equal(_built_with(not_a_constant^), not_a_method)
    for name in [String("linear"), String("Nearest"), String("")]:
        var unknown = _quantile(0.5, "nearest")
        unknown.child2 = Optional(Expr.literal(ScalarValue.from_string(name)))
        assert_equal(_built_with(unknown^), not_a_method, name)
    var arity = (
        where_
        + " takes two arguments, a value and a constant fraction, and a"
        " third, its interpolation method, for any but linear"
    )
    var fourth = _quantile(0.5, "lower")
    fourth.child3 = Optional(Expr.literal(ScalarValue.from_string("lower")))
    assert_equal(_built_with(fourth^), arity)
    # A fourth argument behind an empty third.
    var sparse = _quantile(0.5, "linear")
    sparse.child3 = Optional(Expr.literal(ScalarValue.from_string("lower")))
    assert_equal(_built_with(sparse^), arity)
    var no_fraction = _quantile(0.5, "higher")
    no_fraction.child1 = None
    assert_equal(_built_with(no_fraction^), arity)
    var no_value = _quantile(0.5, "higher")
    no_value.child = None
    assert_equal(_built_with(no_value^), arity)
    # Each of the four names is served.
    for name in [
        String("nearest"),
        String("lower"),
        String("higher"),
        String("midpoint"),
    ]:
        assert_equal(_built_with(_quantile(0.5, name)), "", name)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
