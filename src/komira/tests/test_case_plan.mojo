"""komira's `when(...).then(...).otherwise(...)` as a plan, built over a
hand-made Parquet source with no library.

What it holds:
- a `when` is a CASE of its conditions in order, each with its value, and
  the `otherwise` value as the default; its output name is its first `then`
  value's (`literal` for a literal or a NULL), and `describe` spells every
  branch;
- a condition that is a comparison, `&`, `~`, `is_null`, `is_not_null`, a
  string test or a Boolean literal is taken as it is, and a Boolean column
  is compared with true;
- the values are typed as komira's Python frames type them: two Int literals
  are an Int32 (a CASE in Int64 cast to Int32), an Int literal beside an Int64
  column an Int64, an Int literal beside a Float64 column a Float64 literal,
  an Int64 column beside a Float64 one cast to Float64, a Float32 column
  beside a Float literal a Float32 (computed in Float64), strings a String
  typed by the first value (a large String stays one);
- a NULL value is an Int64 NULL in an Int64 CASE, a Float64 NULL in a
  Float64 one, an Int64 NULL cast to a String in a String one, and the CASE
  takes the type of its other values; a NULL first value types a String CASE
  as a String;
- an alias inside a value or a condition changes nothing;
- a `when` is an expression like any other: `filter` takes it as a
  predicate, an aggregate takes it as its argument;
- every refusal, with its exact message, code and stage: a condition that is
  not a Boolean, a Boolean value, a Date value, strings beside numbers, every
  value NULL, a column that is not there.
"""

from std.testing import TestSuite, assert_equal, assert_true

from komira import col, lit, when
from komira._build import build
from komira._plan import AGG, FILTER, Typed, Verb, describe, encode, field, output_name, scalar, verb
from komira.expr import Expr
from komira_error import KomiraError, Stage
from plan_proto.plan import WireExpr, WireField, WireParquetSource, WirePlan, WirePlanEnvelope, WireSchema
from plan_proto.plan_vocabulary import BinaryOp, DTypeCode, UnaryOp
from proto_codec import decode_proto


def _fields() -> List[WireField]:
    var f = List[WireField]()
    f.append(field("city", 13, 0, True))
    f.append(field("big", 26, 0, True))
    f.append(field("n", 5, 5, True))
    f.append(field("fare", 12, 12, True))
    f.append(field("ok", 1, 1, True))
    f.append(field("f32", 11, 11, True))
    f.append(field("d", 15, 0, True))
    return f^


def _typed(e: Expr) raises -> Typed:
    return scalar(e, _fields())


def _refusal(e: Expr) -> KomiraError:
    try:
        _ = scalar(e, _fields())
    except err:
        return err^
    return KomiraError(Stage.RUNTIME, "typed")


def _unsupported(e: Expr, message: String) raises:
    var err = _refusal(e)
    assert_equal(err.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_equal(String(err), message)
    assert_true(err.stage == Stage.BIND)


def _type(t: Typed) -> String:
    return t.field.name + ":" + String(t.field.arrow_type_id) + ("?" if t.field.nullable else "")


def _case(t: Typed) raises -> WireExpr:
    """The CASE of `t`, under its cast when it has one."""
    if t.expr._oneof0_case == 8:
        return t.expr.cast[0].child[0].copy()
    return t.expr.copy()


def test_a_when_is_a_case_of_its_branches_in_order() raises:
    var e = when(col("n") > 10).then(col("n")).when(col("n") < 0).then(0).otherwise(1)
    var t = _typed(e)
    assert_equal(t.expr._oneof0_case, 10)
    var w = t.expr.when[0].copy()
    assert_equal(len(w.cases), 2)
    assert_equal(w.cases[0].condition[0].binary_op[0].op.value, BinaryOp.BIN_GT)
    assert_equal(w.cases[0].result[0].col_ref.value().name, "n")
    assert_equal(w.cases[1].condition[0].binary_op[0].op.value, BinaryOp.BIN_LT)
    assert_equal(w.cases[1].result[0].literal.value().int_val, 0)
    assert_equal(w.default_expr[0].literal.value().int_val, 1)
    assert_equal(_type(t), "case:5?")
    assert_equal(output_name(e), "n")
    assert_equal(output_name(when(col("ok")).then(1).otherwise(col("n"))), "literal")
    assert_equal(output_name(when(col("ok")).then(None).otherwise(col("n"))), "literal")
    assert_equal(
        describe(when(col("ok")).then("a").when(~col("ok")).then(None).otherwise(1.5)),
        'when(col("ok")).then("a").when(~col("ok")).then(None).otherwise(1.5)',
    )


def _condition(c: Expr) raises -> WireExpr:
    return _typed(when(c).then(1).otherwise(0)).expr.cast[0].child[0].when[0].cases[0].condition[0].copy()


def test_conditions() raises:
    assert_equal(_condition(col("n") == 1)._oneof0_case, 4)
    assert_equal(_condition((col("n") > 1) & col("ok"))._oneof0_case, 4)
    assert_equal(_condition((col("n") > 1) | col("ok"))._oneof0_case, 4)
    assert_equal(_condition(~col("ok")).unary_op[0].op.value, UnaryOp.UN_NOT)
    assert_equal(_condition(col("n").is_null()).unary_op[0].op.value, UnaryOp.UN_IS_NULL)
    assert_equal(_condition(col("n").is_not_null()).unary_op[0].op.value, UnaryOp.UN_IS_NOT_NULL)
    assert_equal(_condition(col("city").str.starts_with("P"))._oneof0_case, 16)
    assert_true(_condition(lit(True)).literal.value().bool_val)
    assert_equal(_condition((col("n") > 1).alias("x"))._oneof0_case, 6)
    # A Boolean column, or a Boolean that is not a test, is compared with
    # true.
    for c in [col("ok"), col("ok").alias("x"), col("ok").cast("bool")]:
        var eq = _condition(c)
        assert_equal(eq.binary_op[0].op.value, BinaryOp.BIN_EQ)
        assert_true(eq.binary_op[0].right[0].literal.value().bool_val)


def test_value_types() raises:
    # Two Int literals are an Int32: an Int64 CASE cast to Int32.
    var t = _typed(when(col("ok")).then(1).otherwise(2))
    assert_equal(t.expr.cast[0].target_arrow_type_id, 4)
    assert_equal(_type(t), "case:4?")
    # An Int literal beside an Int64 column is an Int64; outside Int32, an
    # Int64 literal of its own.
    assert_equal(_type(_typed(when(col("ok")).then(col("n")).otherwise(1))), "case:5?")
    assert_equal(_type(_typed(when(col("ok")).then(1 << 40).otherwise(1))), "case:5?")
    # An Int literal beside a Float64 is a Float64 literal; an Int64 column
    # is cast to Float64.
    var f = _typed(when(col("ok")).then(1).otherwise(col("fare")))
    assert_equal(_type(f), "case:12?")
    assert_equal(f.expr.when[0].cases[0].result[0].literal.value().float_val, 1.0)
    assert_equal(_type(_typed(when(col("ok")).then(2.5).otherwise(col("n")))), "case:12?")
    var g = _typed(when(col("ok")).then(col("n")).otherwise(2.5))
    assert_equal(g.expr.when[0].cases[0].result[0].cast[0].target_arrow_type_id, 12)
    assert_equal(_type(g), "case:12?")
    # A Float32 column beside a Float literal: computed in Float64, cast back.
    var h = _typed(when(col("ok")).then(col("f32")).otherwise(0.5))
    assert_equal(h.expr.cast[0].target_arrow_type_id, 11)
    assert_equal(_type(h), "case:11?")
    # Strings: typed by the first value.
    assert_equal(_type(_typed(when(col("ok")).then("a").otherwise(col("big")))), "case:13?")
    assert_equal(_type(_typed(when(col("ok")).then(col("big")).otherwise("a"))), "case:26?")
    # An alias inside a value changes nothing: the literal is still dynamic.
    var a = _typed(when(col("ok")).then(lit(1).alias("one")).otherwise(col("n")))
    assert_equal(a.expr.when[0].cases[0].result[0]._oneof0_case, 3)
    assert_equal(_type(a), "case:5?")


def _null(e: WireExpr) -> Int:
    return e.literal.value().null_dtype_code.value


def test_null_values() raises:
    var i = _typed(when(col("ok")).then(None).otherwise(col("n")))
    assert_equal(_null(i.expr.when[0].cases[0].result[0]), DTypeCode._DT_INT64)
    assert_equal(_type(i), "case:5?")
    var f = _typed(when(col("ok")).then(col("fare")).otherwise(None))
    assert_equal(_null(f.expr.when[0].default_expr[0]), DTypeCode._DT_FLOAT64)
    assert_equal(_type(f), "case:12?")
    var s = _typed(when(col("ok")).then(None).otherwise(col("big")))
    var cast = s.expr.when[0].cases[0].result[0].cast[0].copy()
    assert_equal(cast.target_arrow_type_id, 13)
    assert_equal(_null(cast.child[0]), DTypeCode._DT_INT64)
    assert_equal(_type(s), "case:13?")
    # Two Int literals and a NULL: an Int32.
    assert_equal(_type(_typed(when(col("ok")).then(1).when(col("n") > 1).then(None).otherwise(2))), "case:4?")


def _plan(var verbs: List[Verb]) raises -> WirePlan:
    var src = decode_proto[WireParquetSource](List[UInt8]())
    src.paths.append("/data/t.parquet")
    src.schema = WireSchema(_fields(), List[String](), List[String]())
    var env = decode_proto[WirePlanEnvelope](encode(build(src^, verbs)))
    return env.plan.value().copy()


def test_a_when_in_a_filter_and_an_aggregate() raises:
    var predicates = List[Expr]()
    predicates.append(when(col("n") > 1).then(col("fare")).otherwise(0) > 2.5)
    var verbs = List[Verb]()
    verbs.append(verb(FILTER, predicates^))
    var p = _plan(verbs^)
    assert_equal(p._oneof0_case, 2)
    assert_equal(p.filter[0].predicate[0].binary_op[0].left[0]._oneof0_case, 10)
    assert_equal(p.filter[0].child[0]._oneof0_case, 1)
    var aggs = List[Expr]()
    aggs.append(when(col("n") > 1).then(col("fare")).otherwise(0).sum().alias("t"))
    var keys = List[String]()
    keys.append("city")
    verbs = List[Verb]()
    verbs.append(verb(AGG, aggs^, keys^))
    p = _plan(verbs^)
    var a = p.project[0].child[0].aggregate[0].copy()
    assert_equal(a.agg_exprs[0].child0[0]._oneof0_case, 10)


def test_refusals() raises:
    var e = _refusal(when(col("n")).then(1).otherwise(0))
    assert_equal(e.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_equal(String(e), "when needs a boolean expression, and this one is of type int64")
    assert_true(e.stage == Stage.BIND)
    _unsupported(
        when(col("ok")).then(True).otherwise(False),
        "when: a branch of type bool is not supported yet; the branches must be numbers (int32, int64, float32, float64) or strings",
    )
    _unsupported(
        when(col("ok")).then(col("d")).otherwise(None),
        "when: a branch of type date32 is not supported yet; the branches must be numbers (int32, int64, float32, float64) or strings",
    )
    _unsupported(when(col("ok")).then("a").otherwise(1), "when: the branches mix strings and numbers; cast them to one type first")
    _unsupported(when(col("ok")).then(None).otherwise(None), "when: every branch is null; give one branch a value")
    var missing = _refusal(when(col("ok")).then(col("nosuch")).otherwise(0))
    assert_equal(missing.code.value(), "COLUMN_NOT_FOUND")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
