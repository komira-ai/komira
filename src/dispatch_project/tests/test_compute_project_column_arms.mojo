# =============================================================================
# test_compute_project_column_arms.mojo: each output family the projection
# evaluator hands to the column evaluator
# =============================================================================
#
# SUBJECT: `compute_project.eval_project_exprs_over_batch`'s arms for CASE,
# REGEXP, SUBSTRING, the string functions, the type-preserving numeric
# functions, a UDF call, EXTRACT, the null tests, the nested extracts and a
# root CAST. Each arm is driven three ways: the expression at the top, under
# an alias, and declared with a type the evaluator does not produce (a
# decline).
#
# The oracle is closed-form: the values of a four-row batch under each
# function. The output field must state the declared type and the
# nullability of the produced column.
#
# Each test names the mutant that turns it red.
# =============================================================================

from std.collections import Optional
from std.testing import TestSuite, assert_true, assert_equal, assert_false

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.list_array import ListArray
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Schema, SchemaBuilder, Field
from arrow.string_array import StringArray
from plan_expr.expr import (
    Expr,
    WhenCaseData,
    BIN_GT,
    BIN_MUL,
    UN_ABS,
    UN_IS_NULL,
)
from plan_expr.scalar_value import ScalarValue
from plan_ir.expr_udf_sites import udf_call_column_key
from plan_ir.logical_plan import ExprArray

from dispatch_project.compute_project import (
    eval_project_exprs_over_batch,
)


# =============================================================================
# Fixture
# =============================================================================


def _c(name: StaticString) -> Expr:
    return Expr.col_ref(String(name))


def _a(var e: Expr) -> Expr:
    return Expr.alias(e^, String("o"))


def _two_s() -> List[Expr]:
    var args = List[Expr]()
    args.append(_c("s"))
    args.append(_c("s"))
    return args^


def _udf() -> Expr:
    """A UDF call over `k`. The evaluator calls nothing: it reads the call's
    output column, which `_batch` holds under `udf_call_column_key`."""
    return Expr.udf_call(
        String("plus_half"), Optional[Int](None), ArrowType.INT64,
        ArrowType.FLOAT64, _c("k"),
    )


def _batch() raises -> RecordBatch:
    """Four rows: `k` INT64 1..4, `v` INT64 [10, -20, NULL, 40], `s` STRING
    ["ab", "Cd", "", "xyz"], `dt` DATE32 [0, 31, 365, 9204] (1970-01-01,
    1970-02-01, 1971-01-01, 1995-03-15), `j` STRING JSON with key `a`, and
    the UDF's output column (`k + 0.5`)."""
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    sb.add_field(Field(String("v"), ArrowType.INT64, True))
    sb.add_field(Field(String("s"), ArrowType.STRING, False))
    sb.add_field(Field(String("dt"), ArrowType.DATE32, False))
    sb.add_field(Field(String("j"), ArrowType.STRING, False))
    sb.add_field(Field(udf_call_column_key(_udf()), ArrowType.FLOAT64, False))
    var k = List[Scalar[DType.int64]]()
    var u = List[Scalar[DType.float64]]()
    for r in range(4):
        k.append(Scalar[DType.int64](r + 1))
        u.append(Scalar[DType.float64](r + 1) + 0.5)
    var v = PrimitiveArray[DType.int64].allocate_nullable(4)
    v.set(0, Scalar[DType.int64](10))
    v.set(1, Scalar[DType.int64](-20))
    v.set(3, Scalar[DType.int64](40))
    v._set_null(2)
    var s = List[String]()
    s.append(String("ab"))
    s.append(String("Cd"))
    s.append(String(""))
    s.append(String("xyz"))
    var dt = List[Scalar[DType.int32]]()
    dt.append(Scalar[DType.int32](0))
    dt.append(Scalar[DType.int32](31))
    dt.append(Scalar[DType.int32](365))
    dt.append(Scalar[DType.int32](9204))
    var j = List[String]()
    for r in range(4):
        j.append(String('{"a": "v') + String(r) + String('"}'))
    var rbb = RecordBatchBuilder.with_capacity(6)
    rbb.add_column(Column.from_primitive[DType.int64](PrimitiveArray[DType.int64].from_list(k)))
    rbb.add_column(Column.from_primitive[DType.int64](v^))
    rbb.add_column(Column.from_string(StringArray.from_strings(s)))
    rbb.add_column(
        Column.from_primitive_with_arrow_type[DType.int32](
            PrimitiveArray[DType.int32].from_list(dt), ArrowType.DATE32
        )
    )
    rbb.add_column(Column.from_string(StringArray.from_strings(j)))
    rbb.add_column(Column.from_primitive[DType.float64](PrimitiveArray[DType.float64].from_list(u)))
    return rbb.build(sb.build())


def _run(var e: Expr, declared: ArrowType) raises -> Optional[RecordBatch]:
    """Project the single output `e` (named `o`) declared `declared`."""
    var exprs = ExprArray()
    exprs.append(e^)
    var sb = SchemaBuilder()
    sb.add_field(Field(String("o"), declared, True))
    return eval_project_exprs_over_batch(_batch(), exprs, sb.build())


def _served(var e: Expr, declared: ArrowType) raises -> RecordBatch:
    var out = _run(e^, declared)
    assert_true(Bool(out), "the output is served")
    var b = out.take()
    assert_equal(b.num_rows(), 4, "one value per row")
    assert_equal(b.schema.field_name(0), String("o"))
    assert_true(b.schema.field_arrow_type(0) == declared, "the declared type")
    return b^


def _declined(var e: Expr, declared: ArrowType) raises:
    assert_false(Bool(_run(e^, declared)), "a type the arm does not produce declines")


def _case() -> Expr:
    var cases = List[WhenCaseData]()
    cases.append(
        WhenCaseData(
            Expr.binary(BIN_GT, _c("k"), Expr.literal(ScalarValue.from_int(2))),
            _c("s"),
        )
    )
    return Expr.when(cases^, Expr.literal(ScalarValue.from_string(String("-"))))


# =============================================================================
# The arms
# =============================================================================


def test_a_case_output_goes_to_the_case_evaluator() raises:
    """`CASE WHEN k > 2 THEN s ELSE '-' END`, a STRING result the walkers
    cannot build. Mutant: the arm's alias branch evaluating `e` instead of
    its child (the CASE evaluator then raises on the alias node)."""
    var out = _served(_case(), ArrowType.STRING)
    var col = out.column_as_string(0)
    assert_equal(col.get(0), String("-"))
    assert_equal(col.get(3), String("xyz"))
    out = _served(_a(_case()), ArrowType.STRING)
    assert_equal(out.column_as_string(0).get(2), String(""))
    _declined(_case(), ArrowType.INT64)


def test_a_regexp_output_goes_to_the_column_evaluator() raises:
    """`regexp_like(s, '^[a-z]')` is BOOL. Mutant: the declared-type check of
    the arm removed (the STRING declaration is then served with a BOOL
    column)."""
    var out = _served(Expr.regexp_like(_c("s"), String("^[a-z]")), ArrowType.BOOL)
    var col = out.column_as_boolean(0)
    assert_true(col.get(0))
    assert_false(col.get(1))
    assert_true(col.get(3))
    out = _served(_a(Expr.regexp_like(_c("s"), String("^[a-z]"))), ArrowType.BOOL)
    assert_false(out.column_as_boolean(0).get(2))
    _declined(Expr.regexp_like(_c("s"), String("^[a-z]")), ArrowType.STRING)


def test_a_substring_output_goes_to_the_column_evaluator() raises:
    """`substring(s, 1, 1)`. Mutant: the arm's alias branch evaluating `e`."""
    var out = _served(Expr.substring(_c("s"), 1, 1), ArrowType.STRING)
    assert_equal(out.column_as_string(0).get(1), String("C"))
    out = _served(_a(Expr.substring(_c("s"), 1, 1)), ArrowType.STRING)
    assert_equal(out.column_as_string(0).get(3), String("x"))
    _declined(Expr.substring(_c("s"), 1, 1), ArrowType.INT64)


def test_the_string_functions_go_to_the_column_evaluator() raises:
    """`upper(s)` (EXPR_STRING_FN), `concat(s, s)` (EXPR_STRING_FN_N), and an
    alias of each. Mutant: EXPR_STRING_FN_N dropped from the arm's direct
    test (the concat node is then evaluated as if it were an alias)."""
    var out = _served(Expr.upper(_c("s")), ArrowType.STRING)
    assert_equal(out.column_as_string(0).get(1), String("CD"))
    out = _served(_a(Expr.upper(_c("s"))), ArrowType.STRING)
    assert_equal(out.column_as_string(0).get(0), String("AB"))
    out = _served(Expr.concat(_two_s()), ArrowType.STRING)
    assert_equal(out.column_as_string(0).get(3), String("xyzxyz"))
    out = _served(_a(Expr.concat(_two_s())), ArrowType.STRING)
    assert_equal(out.column_as_string(0).get(0), String("abab"))
    _declined(Expr.upper(_c("s")), ArrowType.INT64)


def test_a_numeric_function_goes_to_the_column_evaluator() raises:
    """`abs(v)` keeps INT64 and the NULL. Mutant: the arm's alias branch
    evaluating `e`."""
    var out = _served(Expr.unary(UN_ABS, _c("v")), ArrowType.INT64)
    var col = out.column_as_primitive_int64(0)
    assert_equal(Int(col.get(1)), 20)
    assert_true(col.is_null(2), "abs(NULL) is NULL")
    out = _served(_a(Expr.unary(UN_ABS, _c("v"))), ArrowType.INT64)
    assert_equal(Int(out.column_as_primitive_int64(0).get(3)), 40)
    _declined(Expr.unary(UN_ABS, _c("v")), ArrowType.FLOAT64)


def test_a_udf_call_anywhere_goes_to_the_column_evaluator() raises:
    """The call alone, under an alias, and inside arithmetic (`f(k) * 2`,
    which no top-level predicate matches). Mutant: the arm's test made "is
    a UDF node" (the product then reaches the walkers and declines)."""
    var out = _served(_udf(), ArrowType.FLOAT64)
    assert_equal(out.column_as_primitive_float64(0).get(0), 1.5)
    out = _served(_a(_udf()), ArrowType.FLOAT64)
    assert_equal(out.column_as_primitive_float64(0).get(3), 4.5)
    out = _served(
        Expr.binary(BIN_MUL, _udf(), Expr.literal(ScalarValue.from_float(2.0))),
        ArrowType.FLOAT64,
    )
    assert_equal(out.column_as_primitive_float64(0).get(1), 5.0)
    _declined(_udf(), ArrowType.INT64)


def test_an_extract_output_carries_the_declared_field() raises:
    """`year(dt)` is INT64 and its field is carried from the declaration.
    Mutant: the arm's alias branch evaluating `e`."""
    var out = _served(Expr.year(_c("dt")), ArrowType.INT64)
    var col = out.column_as_primitive_int64(0)
    assert_equal(Int(col.get(0)), 1970)
    assert_equal(Int(col.get(2)), 1971)
    out = _served(_a(Expr.year(_c("dt"))), ArrowType.INT64)
    assert_equal(Int(out.column_as_primitive_int64(0).get(3)), 1995)
    _declined(Expr.year(_c("dt")), ArrowType.INT32)


def test_a_null_test_reads_any_columns_validity() raises:
    """`v IS NULL` over an INT64 column (the translator's null test takes a
    STRING only). Mutant: the arm removed (the expression then reaches the
    walkers, whose translator refuses it, and declines)."""
    var out = _served(Expr.unary(UN_IS_NULL, _c("v")), ArrowType.BOOL)
    var col = out.column_as_boolean(0)
    assert_false(col.get(0))
    assert_true(col.get(2))
    out = _served(_a(Expr.unary(UN_IS_NULL, _c("v"))), ArrowType.BOOL)
    assert_true(out.column_as_boolean(0).get(2))
    _declined(Expr.unary(UN_IS_NULL, _c("v")), ArrowType.INT64)


def test_a_nested_extract_goes_to_the_column_evaluator() raises:
    """`json_extract_string(j, '$.a')`. Mutant: the arm's alias branch
    evaluating `e`."""
    var out = _served(Expr.json_extract_string(_c("j"), String("$.a")), ArrowType.STRING)
    assert_equal(out.column_as_string(0).get(2), String("v2"))
    out = _served(_a(Expr.json_extract_string(_c("j"), String("$.a"))), ArrowType.STRING)
    assert_equal(out.column_as_string(0).get(0), String("v0"))
    _declined(Expr.json_extract_string(_c("j"), String("$.a")), ArrowType.INT64)


def _parts_batch() raises -> RecordBatch:
    """One LIST<STRING> column `parts`: ["a", "b"] and ["c"]."""
    var lists = List[List[String]]()
    var first = List[String]()
    first.append(String("a"))
    first.append(String("b"))
    lists.append(first^)
    var second = List[String]()
    second.append(String("c"))
    lists.append(second^)
    var valid = List[Bool]()
    valid.append(True)
    valid.append(True)
    var sb = SchemaBuilder()
    sb.add_field(Field.list_of_string(String("parts"), False))
    var rbb = RecordBatchBuilder.with_capacity(1)
    rbb.add_column(Column.from_list(ListArray.from_string_lists(lists, valid)))
    return rbb.build(sb.build())


def test_a_list_subscript_goes_to_the_column_evaluator() raises:
    """`parts[2]` over a LIST<STRING> column is served, at the top and under an
    alias; the second element is read and a one-element list gives NULL."""
    for aliased in range(2):
        var e = Expr.list_get(_c("parts"), Expr.literal(ScalarValue.from_int(2)))
        if aliased == 1:
            e = _a(e^)
        var exprs = ExprArray()
        exprs.append(e^)
        var osb = SchemaBuilder()
        osb.add_field(Field(String("o"), ArrowType.STRING, True))
        var out = eval_project_exprs_over_batch(_parts_batch(), exprs, osb.build())
        assert_true(Bool(out), "the list subscript is served")
        var b = out.take()
        var col = b.column_as_string(0)
        assert_equal(col.get(0), String("b"))
        assert_true(col.is_null(1))


def test_a_root_cast_goes_to_the_column_evaluator() raises:
    """`CAST(v AS DOUBLE)` keeps the NULL. Mutant: the arm's alias branch
    evaluating `e`."""
    var out = _served(Expr.cast(_c("v"), DType.float64), ArrowType.FLOAT64)
    var col = out.column_as_primitive_float64(0)
    assert_equal(col.get(1), -20.0)
    assert_true(col.is_null(2))
    out = _served(_a(Expr.cast(_c("k"), DType.float64)), ArrowType.FLOAT64)
    assert_equal(out.column_as_primitive_float64(0).get(3), 4.0)
    _declined(Expr.cast(_c("k"), DType.float64), ArrowType.INT64)


# =============================================================================
# Every arm under two aliases
# =============================================================================


def _a2(var e: Expr) -> Expr:
    """`e` under two aliases, as a binder leaves an output that a subquery
    named and the outer query named again."""
    return Expr.alias(Expr.alias(e^, String("inner")), String("o"))


def _case_v() -> Expr:
    """`CASE WHEN k > 2 THEN v ELSE 0 END`: row 2 (k = 3) takes `v`, which is
    NULL there."""
    var cases = List[WhenCaseData]()
    cases.append(
        WhenCaseData(
            Expr.binary(BIN_GT, _c("k"), Expr.literal(ScalarValue.from_int(2))),
            _c("v"),
        )
    )
    return Expr.when(cases^, Expr.literal(ScalarValue.from_int(0)))


def test_a_case_under_two_aliases_keeps_its_null() raises:
    """DuckDB answers `SELECT o FROM (SELECT CASE WHEN k > 2 THEN v ELSE 0
    END AS inner FROM t) AS q(o)` over this batch with 0, 0, NULL, 40: an
    alias is a name, so row 2 takes `v`, which is NULL. One alias was served
    by the CASE evaluator; two aliases went to the walkers, which read
    values only and answered row 2 as a valid 0. Mutant (red): the route
    predicates and the arms unwrap one alias level only, as before the
    fix."""
    var out = _served(_a2(_case_v()), ArrowType.INT64)
    var col = out.column_as_primitive_int64(0)
    assert_equal(Int(col.get(0)), 0)
    assert_equal(Int(col.get(1)), 0)
    assert_true(col.is_null(2), "row 2 takes v, which is NULL")
    assert_equal(Int(col.get(3)), 40)
    assert_true(out.schema.field_nullable(0), "the field states the NULL")
    # One alias gives the same answer.
    var one = _served(_a(_case_v()), ArrowType.INT64)
    assert_true(one.column_as_primitive_int64(0).is_null(2))


def test_a_date_add_output_is_a_date32_column_from_the_column_evaluator() raises:
    """`dt + 7` and `dt + INTERVAL '1' MONTH`-style shifts are DATE32 outputs
    no walker family produces. Day 31 (1970-02-01) plus 7 days is 38, plus one
    month is 59 (1970-03-01); a declared type other than DATE32 declines."""
    var out = _served(Expr.date_add(0, 7, _c("dt")), ArrowType.DATE32)
    var col = out.column_as_primitive_int32(0)
    assert_equal(Int(col.get(0)), 7)
    assert_equal(Int(col.get(1)), 38)
    assert_equal(Int(col.get(3)), 9211)
    out = _served(_a(Expr.date_add(1, 0, _c("dt"))), ArrowType.DATE32)
    assert_equal(Int(out.column_as_primitive_int32(0).get(1)), 59)
    out = _served(_a2(Expr.date_add(0, -1, _c("dt"))), ArrowType.DATE32)
    assert_equal(Int(out.column_as_primitive_int32(0).get(0)), -1)
    _declined(Expr.date_add(0, 7, _c("dt")), ArrowType.INT32)


def test_a_cast_of_date_add_to_timestamp_us_is_served_at_midnight() raises:
    """`CAST(dt + 1 day AS TIMESTAMP)` takes the cast route and conforms to a
    declared TIMESTAMP_US: day 31 plus one is day 32 at midnight."""
    var e = Expr.cast_to_arrow(Expr.date_add(0, 1, _c("dt")), ArrowType.TIMESTAMP_US)
    var out = _served(e^, ArrowType.TIMESTAMP_US)
    var col = out.column_as_primitive_int64(0)
    assert_equal(Int(col.get(1)), 32 * 86_400_000_000)
    assert_equal(Int(col.get(3)), 9205 * 86_400_000_000)
    var aliased = _a(Expr.cast_to_arrow(Expr.date_add(0, 1, _c("dt")), ArrowType.TIMESTAMP_US))
    out = _served(aliased^, ArrowType.TIMESTAMP_US)
    assert_equal(Int(out.column_as_primitive_int64(0).get(0)), 86_400_000_000)


def test_every_column_arm_serves_its_output_under_two_aliases() raises:
    """Each family the walkers cannot build, under two aliases, is served
    with the value it has at the top. Mutant (red): any one of the
    `_is_*_output` predicates matching one alias level only (that output
    then reaches the walkers, which decline it)."""
    var out = _served(_a2(Expr.regexp_like(_c("s"), String("^[a-z]"))), ArrowType.BOOL)
    assert_false(out.column_as_boolean(0).get(1))
    out = _served(_a2(Expr.substring(_c("s"), 1, 1)), ArrowType.STRING)
    assert_equal(out.column_as_string(0).get(1), String("C"))
    out = _served(_a2(Expr.upper(_c("s"))), ArrowType.STRING)
    assert_equal(out.column_as_string(0).get(1), String("CD"))
    out = _served(_a2(Expr.concat(_two_s())), ArrowType.STRING)
    assert_equal(out.column_as_string(0).get(0), String("abab"))
    out = _served(_a2(Expr.unary(UN_ABS, _c("v"))), ArrowType.INT64)
    assert_equal(Int(out.column_as_primitive_int64(0).get(1)), 20)
    assert_true(out.column_as_primitive_int64(0).is_null(2), "abs(NULL) is NULL")
    out = _served(_a2(_udf()), ArrowType.FLOAT64)
    assert_equal(out.column_as_primitive_float64(0).get(3), 4.5)
    out = _served(_a2(Expr.year(_c("dt"))), ArrowType.INT64)
    assert_equal(Int(out.column_as_primitive_int64(0).get(3)), 1995)
    out = _served(_a2(Expr.unary(UN_IS_NULL, _c("v"))), ArrowType.BOOL)
    assert_true(out.column_as_boolean(0).get(2))
    assert_false(out.column_as_boolean(0).get(0))
    out = _served(_a2(Expr.json_extract_string(_c("j"), String("$.a"))), ArrowType.STRING)
    assert_equal(out.column_as_string(0).get(2), String("v2"))
    out = _served(_a2(Expr.cast(_c("k"), DType.int32)), ArrowType.INT32)
    assert_equal(Int(out.column_as_primitive_int32(0).get(3)), 4)
    out = _served(
        _a2(Expr.literal(ScalarValue.from_string(String("lit")))), ArrowType.STRING
    )
    assert_equal(out.column_as_string(0).get(3), String("lit"))
    # A NULL literal declines under two aliases, as it does at the top.
    _declined(_a2(Expr.literal(ScalarValue.null(DType.int64))), ArrowType.INT64)


def test_a_row_sample_key_output_is_an_int64_column_from_the_column_evaluator() raises:
    """`row_sample_key(0, k)` is an INT64 output no walker family produces.
    Under seed 0 the key of id 1 is -5783649735590315730; `k` has no NULL, so
    the field states no NULL; a column with a NULL id (`v`) states it."""
    var out = _served(Expr.row_sample_key(0, _c("k")), ArrowType.INT64)
    var col = out.column_as_primitive_int64(0)
    assert_equal(col.get(0), Int64(-5783649735590315730))
    assert_false(out.schema.field_nullable(0), "no NULL id, no NULL key")
    out = _served(_a(Expr.row_sample_key(0, _c("k"))), ArrowType.INT64)
    assert_equal(
        out.column_as_primitive_int64(0).get(0), Int64(-5783649735590315730)
    )
    out = _served(_a2(Expr.row_sample_key(0, _c("v"))), ArrowType.INT64)
    assert_true(out.column_as_primitive_int64(0).is_null(2), "row 2 has a NULL id")
    assert_true(out.schema.field_nullable(0), "the field states the NULL")
    _declined(Expr.row_sample_key(0, _c("k")), ArrowType.INT32)
    _declined(Expr.row_sample_key(0, _c("k")), ArrowType.BOOL)


def test_a_row_sample_in_range_output_is_a_boolean_column_from_the_column_evaluator() raises:
    """The hash of id 1 under seed 0 is 0x2fbc..., inside [0x2000..., 0x3000...)
    and outside [0, 0x2000...); a NULL id is NULL; a declared INT64 declines."""
    var inside = _served(
        Expr.row_sample_in_range(
            0, 0x2000000000000000, 0x3000000000000000, True, _c("k")
        ),
        ArrowType.BOOL,
    )
    assert_true(inside.column_as_boolean(0).get(0))
    var outside = _served(
        _a(Expr.row_sample_in_range(0, 0, 0x2000000000000000, True, _c("k"))),
        ArrowType.BOOL,
    )
    assert_false(outside.column_as_boolean(0).get(0))
    var with_null = _served(
        _a2(Expr.row_sample_in_range(0, 0, 0, False, _c("v"))), ArrowType.BOOL
    )
    assert_true(with_null.column_as_boolean(0).is_null(2))
    assert_false(with_null.column_as_boolean(0).is_null(0))
    assert_true(with_null.schema.field_nullable(0))
    _declined(Expr.row_sample_in_range(0, 0, 0, False, _c("k")), ArrowType.INT64)


def test_a_row_sample_mix_output_is_an_int64_column_from_the_column_evaluator() raises:
    """`row_sample_mix(k, 0)` over id 1 is 2806482627441532945; the mix of
    `k` and `v` is NULL on row 2, where `v` is NULL; a declared type other
    than INT64 declines."""
    var zero = Expr.literal(ScalarValue.from_int64(0))
    var out = _served(Expr.row_sample_mix(_c("k"), zero.copy()), ArrowType.INT64)
    assert_equal(
        out.column_as_primitive_int64(0).get(0), Int64(2806482627441532945)
    )
    out = _served(Expr.row_sample_mix(_c("k"), _c("v")), ArrowType.INT64)
    assert_true(out.column_as_primitive_int64(0).is_null(2))
    assert_false(out.column_as_primitive_int64(0).is_null(3))
    assert_true(out.schema.field_nullable(0))
    _declined(Expr.row_sample_mix(_c("k"), zero.copy()), ArrowType.DATE32)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
