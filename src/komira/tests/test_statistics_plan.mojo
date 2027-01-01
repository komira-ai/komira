"""komira._plan: the plans of `Expr.median`, `std`, `var` and `quantile`, built
over a hand-made Parquet source with no library.

What it holds:
- each statistic lowers to its engine aggregate (MEDIAN, STDDEV_SAMP and
  STDDEV_POP, VAR_SAMP and VAR_POP by ddof, QUANTILE_CONT), each a nullable
  float64 under polars' output name, in a select (one group) and under
  group_by + agg; `std` and `var` with no ddof are the sample ones;
- quantile_cont's fraction is the aggregate's second slot, a float64 literal;
  each of polars' methods but "linear" ("nearest", polars' default, "lower",
  "higher" and "midpoint") is its third slot, a string literal of its name,
  and "linear" has no third slot;
- every refusal by name, with its code and exact message: a ddof that is
  neither 0 nor 1, an interpolation that is none of polars' five methods
  (naming them), a fraction outside 0 to 1, and a statistic of a column that is not
  a number, a statistic over rows (inside `over`, or beside a column of
  `select`, `with_columns` or `filter`), which no window function computes;
  and how each is spelled in a refusal.
"""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import col
from komira._build import build
from komira._plan import (
    AGG,
    FILTER,
    SELECT,
    Verb,
    WITH_COLUMNS,
    describe,
    encode,
    field,
    verb,
)
from komira._types import ARROW_BOOL, ARROW_FLOAT64, ARROW_INT64, ARROW_STRING
from komira.expr import Expr
from komira_error import KomiraError, Stage
from plan_proto.plan import WireAggExpr, WireField, WireParquetSource, WirePlan, WirePlanEnvelope, WireSchema
from plan_proto.plan_vocabulary import AggFn, ScalarKind
from proto_codec import decode_proto


def _fields() -> List[WireField]:
    var f = List[WireField]()
    f.append(field("city", ARROW_STRING, 0, True))
    f.append(field("fare", ARROW_FLOAT64, 12, True))
    f.append(field("n", ARROW_INT64, 5, True))
    f.append(field("ok", ARROW_BOOL, 1, True))
    return f^


def _source() raises -> WireParquetSource:
    var src = decode_proto[WireParquetSource](List[UInt8]())
    src.paths.append("/data/t.parquet")
    src.schema = WireSchema(_fields(), List[String](), List[String]())
    return src^


def _plan(var verbs: List[Verb]) raises -> WirePlan:
    var env = decode_proto[WirePlanEnvelope](encode(build(_source(), verbs)))
    return env.plan.value().copy()


def _names(p: WirePlan) -> String:
    var out = String("")
    for f in p.output_schema.value().fields:
        out += f.name + ":" + String(f.arrow_type_id) + ("?" if f.nullable else "") + " "
    return out


def _select(var exprs: List[Expr]) -> List[Verb]:
    var verbs = List[Verb]()
    verbs.append(verb(SELECT, exprs^))
    return verbs^


def _agg(var keys: List[String], var aggs: List[Expr]) -> List[Verb]:
    var verbs = List[Verb]()
    verbs.append(verb(AGG, aggs^, keys^))
    return verbs^


def _refusal(var e: Expr) raises -> KomiraError:
    var exprs = List[Expr]()
    exprs.append(e^)
    var src = _source()
    try:
        _ = build(src^, _select(exprs^))
    except err:
        return err^
    return KomiraError(Stage.RUNTIME, "built")


def _aggs(p: WirePlan) -> List[WireAggExpr]:
    return p.project[0].child[0].aggregate[0].agg_exprs.copy()


def test_each_statistic_lowers_to_its_aggregate_as_a_nullable_float64() raises:
    var exprs = List[Expr]()
    exprs.append(col("n").median())
    exprs.append(col("fare").std().alias("s"))
    exprs.append(col("fare").std(ddof=0).alias("s0"))
    exprs.append(col("n").var().alias("v"))
    exprs.append(col("n").var(0).alias("v0"))
    exprs.append(col("fare").quantile(0.25, "linear").alias("q"))
    var p = _plan(_select(exprs^))
    assert_equal(_names(p), "n:12? s:12? s0:12? v:12? v0:12? q:12? ")
    var aggs = _aggs(p)
    assert_equal(Int(aggs[0].func.value), AggFn.AGG_MEDIAN)
    assert_equal(Int(aggs[1].func.value), AggFn.AGG_STDDEV_SAMP)
    assert_equal(Int(aggs[2].func.value), AggFn.AGG_STDDEV_POP)
    assert_equal(Int(aggs[3].func.value), AggFn.AGG_VAR_SAMP)
    assert_equal(Int(aggs[4].func.value), AggFn.AGG_VAR_POP)
    assert_equal(Int(aggs[5].func.value), AggFn.AGG_QUANTILE_CONT)
    for i in range(5):
        assert_true(aggs[i].has_child0)
        assert_false(aggs[i].has_child1)
    assert_equal(aggs[0].child0[0].col_ref.value().name, "n")
    assert_equal(aggs[1].child0[0].col_ref.value().name, "fare")


def test_quantile_cont_holds_its_fraction_as_a_float64_literal() raises:
    var aggs = List[Expr]()
    aggs.append(col("fare").quantile(0.9, interpolation="linear").alias("p90"))
    aggs.append(col("n").quantile(1.0, "linear"))
    var keys = List[String]()
    keys.append("city")
    var p = _plan(_agg(keys^, aggs^))
    assert_equal(_names(p), "city:13? p90:12? n:12? ")
    var node = p.project[0].child[0].aggregate[0].copy()
    assert_equal(node.group_by[0].col_ref.value().name, "city")
    for i in range(2):
        assert_equal(Int(node.agg_exprs[i].func.value), AggFn.AGG_QUANTILE_CONT)
        assert_true(node.agg_exprs[i].has_child1)
    var fraction = node.agg_exprs[0].child1[0].literal.value().copy()
    assert_equal(Int(fraction.dtype_code.value), 12)
    assert_equal(fraction.float_val, 0.9)
    assert_equal(node.agg_exprs[1].child1[0].literal.value().float_val, 1.0)
    assert_equal(node.agg_exprs[0].child0[0].col_ref.value().name, "fare")
    # "linear" sends no method: the plan of SQL's quantile_cont.
    for i in range(2):
        assert_false(node.agg_exprs[i].has_child2)
        assert_false(node.agg_exprs[i].has_child3)


def test_each_method_but_linear_is_the_third_slot_a_string_of_its_name() raises:
    var exprs = List[Expr]()
    exprs.append(col("fare").quantile(0.5).alias("d"))
    exprs.append(col("fare").quantile(0.5, "nearest").alias("n"))
    exprs.append(col("fare").quantile(0.5, "lower").alias("l"))
    exprs.append(col("n").quantile(0.5, "higher").alias("h"))
    exprs.append(col("n").quantile(0.5, interpolation="midpoint").alias("m"))
    exprs.append(col("n").quantile(0.5, "linear").alias("i"))
    var p = _plan(_select(exprs^))
    assert_equal(_names(p), "d:12? n:12? l:12? h:12? m:12? i:12? ")
    var aggs = _aggs(p)
    var names = List[String]()
    names.append("nearest")
    names.append("nearest")
    names.append("lower")
    names.append("higher")
    names.append("midpoint")
    for i in range(5):
        assert_equal(Int(aggs[i].func.value), AggFn.AGG_QUANTILE_CONT)
        assert_true(aggs[i].has_child1)
        assert_true(aggs[i].has_child2)
        assert_false(aggs[i].has_child3)
        var method = aggs[i].child2[0].literal.value().copy()
        assert_true(method.kind.value == ScalarKind.SCALAR_KIND_STRING)
        assert_equal(method.string_val, names[i])
    assert_true(aggs[5].has_child1)
    assert_false(aggs[5].has_child2)


def test_a_ddof_that_is_neither_0_nor_1_is_refused_by_name() raises:
    var e = _refusal(col("fare").std(ddof=2))
    assert_equal(e.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_equal(
        String(e),
        'col("fare").std(): ddof=2 is not supported; use ddof=1, the sample std, or ddof=0, the population std',
    )
    e = _refusal(col("n").var(-1))
    assert_equal(e.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_equal(
        String(e),
        'col("n").var(): ddof=-1 is not supported; use ddof=1, the sample var, or ddof=0, the population var',
    )


def test_an_interpolation_that_is_not_one_of_polars_methods_is_refused_by_name() raises:
    # polars' "equiprobable" is not served; the names are polars' own, in
    # lower case.
    for how in ["equiprobable", "Nearest", "", "linear "]:
        var e = _refusal(col("fare").quantile(0.5, how))
        assert_equal(e.code.value(), "EXPRESSION_UNSUPPORTED")
        assert_equal(
            String(e),
            'col("fare").quantile(): interpolation="' + how + '" is not supported; use "nearest", "lower", "higher", "midpoint" or "linear"',
        )


def test_a_fraction_outside_zero_to_one_is_refused_by_name() raises:
    var e = _refusal(col("fare").quantile(1.5, "linear"))
    assert_equal(e.code.value(), "ARGUMENT_INVALID")
    assert_equal(String(e), 'col("fare").quantile(): the quantile is a number from 0 to 1, not 1.5')
    e = _refusal(col("fare").quantile(-0.25, "linear"))
    assert_equal(String(e), 'col("fare").quantile(): the quantile is a number from 0 to 1, not -0.25')


def test_a_statistic_of_a_column_that_is_not_a_number_is_refused_by_name() raises:
    var e = _refusal(col("city").median())
    assert_equal(e.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_equal(String(e), 'col("city").median(): median is over Int64 and Float64 columns, not String')
    e = _refusal(col("ok").std())
    assert_equal(String(e), 'col("ok").std(): std is over Int64 and Float64 columns, not Boolean')
    e = _refusal(col("ok").var(0))
    assert_equal(String(e), 'col("ok").var(): var is over Int64 and Float64 columns, not Boolean')
    e = _refusal(col("city").quantile(0.5, "linear"))
    assert_equal(String(e), 'col("city").quantile(): quantile is over Int64 and Float64 columns, not String')


def test_each_statistic_is_spelled_in_a_refusal() raises:
    assert_equal(describe(col("n").median()), 'col("n").median()')
    assert_equal(describe(col("n").std()), 'col("n").std()')
    assert_equal(describe(col("n").var(ddof=0)), 'col("n").var()')
    assert_equal(describe(col("n").quantile(0.5, "linear")), 'col("n").quantile()')


def _verb_refusal(kind: Int, var exprs: List[Expr]) raises -> KomiraError:
    var verbs = List[Verb]()
    verbs.append(verb(kind, exprs^))
    var src = _source()
    try:
        _ = build(src^, verbs)
    except err:
        return err^
    return KomiraError(Stage.RUNTIME, "built")


comptime _NO_WINDOW = " over rows (a window) is not supported: the plan has no window function for it; aggregate it in group_by().agg(...) and join the result"


def test_a_statistic_over_rows_is_refused_by_name() raises:
    # Inside over(): the engine has no window function for it, so it is not
    # built as another window.
    var e = _verb_refusal(WITH_COLUMNS, [col("fare").median().over("city")])
    assert_equal(e.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_true(e.stage == Stage.BIND)
    assert_equal(String(e), 'with_columns: median() of "fare"' + _NO_WINDOW)
    e = _verb_refusal(WITH_COLUMNS, [col("n").quantile(0.5, "linear").over("city").alias("q")])
    assert_equal(String(e), 'with_columns: quantile() of "n"' + _NO_WINDOW)
    # Beside a column: a broadcast, the window of the whole frame.
    e = _verb_refusal(SELECT, [col("n"), col("fare").std()])
    assert_equal(e.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_equal(String(e), 'select: std() of "fare"' + _NO_WINDOW)
    e = _verb_refusal(WITH_COLUMNS, [col("fare").var(ddof=0)])
    assert_equal(String(e), 'with_columns: var() of "fare"' + _NO_WINDOW)
    e = _verb_refusal(FILTER, [col("fare") > col("fare").median()])
    assert_equal(String(e), 'filter: median() of "fare"' + _NO_WINDOW)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
