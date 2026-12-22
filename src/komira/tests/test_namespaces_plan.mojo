"""komira's `.str` and `.dt` functions as a plan, built over a hand-made
Parquet source with no library.

What it holds:
- `str.to_lowercase`, `str.to_uppercase` and `str.len_chars` are the
  engine's string functions `lower`, `upper` and `length` over their input, a
  nullable String (an Int64 for `length`), over a String and a large String;
- `str.starts_with`, `str.ends_with` and `str.contains(literal=True)` are its
  string tests carrying the text given (the empty text too), a nullable
  Boolean that `filter` takes as its predicate;
- `dt.truncate("1d" | "1w" | "1mo")` is the EXTRACT of `trunc_day`,
  `trunc_week` or `trunc_month`, of its input's own field renamed
  `date_trunc`: a Date stays a Date, a Datetime keeps its unit, a column
  that is never NULL stays so;
- each keeps its input's output name, and `describe` spells it as polars
  does;
- `str.strip_chars`, `str.strip_chars_start` and `str.strip_chars_end` are a
  regular-expression replace of every match (`g`) of a run of the
  characters given, each once and written as its own text (a character the
  expression reads as an operator escaped, one of two bytes whole), or of
  Unicode's White_Space when none are; an empty set is the input itself;
- `+` of two String expressions is concat under a CASE with an arm for each
  operand that can be NULL, a String literal on either side having none, and
  of two literals the concat alone;
- every refusal by name, with its exact message, code and stage:
  `str.contains` with a regular expression, refused before the input is
  typed (so before a column that is not there); each string function of a
  number, a Boolean or a Date; `dt.truncate` to a multiple of a unit and to
  another unit (each spelling komira's Python frames list), with Python's
  quoting of a text holding a quote; a truncation of an Int64, a String, a
  Date64 and a Datetime with a time zone; a column that is not there;
  `str.strip_chars` (and its two sides) of a number; `+` of a String and a
  number.
"""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import col, lit
from komira._build import build
from komira._plan import FILTER, SELECT, Typed, Verb, describe, encode, field, item, output_name, scalar, verb
from komira.expr import Expr
from komira_error import KomiraError, Stage
from plan_proto.plan import WireField, WireParquetSource, WirePlan, WirePlanEnvelope, WireSchema
from plan_proto.plan_vocabulary import ExtractField, RegexpOp, StringFn, StringFnN, StringOp, UnaryOp
from proto_codec import decode_proto


def _fields() -> List[WireField]:
    var f = List[WireField]()
    f.append(field("city", 13, 0, True))
    f.append(field("big", 26, 0, True))
    f.append(field("n", 5, 5, True))
    f.append(field("ok", 1, 1, True))
    f.append(field("day", 15, 0, False))
    f.append(field("ms", 16, 0, True))
    f.append(field("at", 24, 5, True))
    f.append(field("ts", 17, 5, True))
    var zoned = field("zoned", 25, 5, True)
    zoned.tz = "UTC"
    f.append(zoned^)
    return f^


def _source() raises -> WireParquetSource:
    var src = decode_proto[WireParquetSource](List[UInt8]())
    src.paths.append("/data/t.parquet")
    src.schema = WireSchema(_fields(), List[String](), List[String]())
    return src^


def _plan(var verbs: List[Verb]) raises -> WirePlan:
    var env = decode_proto[WirePlanEnvelope](encode(build(_source(), verbs)))
    return env.plan.value().copy()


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


def _string_fn(e: Expr, op: Int, column: String, arrow: UInt32) raises:
    var t = _typed(e)
    assert_equal(t.expr.string_fn[0].op.value, op)
    assert_equal(t.expr.string_fn[0].child[0].col_ref.value().name, column)
    assert_equal(t.field.name, "string_fn")
    assert_equal(t.field.arrow_type_id, arrow)
    assert_true(t.field.nullable)


def _string_op(e: Expr, op: Int, pattern: String) raises:
    var t = _typed(e)
    assert_equal(t.expr.string_op[0].op.value, op)
    assert_equal(t.expr.string_op[0].child[0].col_ref.value().name, "city")
    assert_equal(t.expr.string_op[0].pattern, pattern)
    assert_equal(t.field.name, "str_op")
    assert_equal(t.field.arrow_type_id, 1)
    assert_true(t.field.nullable)


def test_string_functions() raises:
    _string_fn(col("city").str.to_lowercase(), StringFn.STRFN_LOWER, "city", 13)
    _string_fn(col("city").str.to_uppercase(), StringFn.STRFN_UPPER, "city", 13)
    _string_fn(col("city").str.len_chars(), StringFn.STRFN_LENGTH, "city", 5)
    _string_fn(col("big").str.to_lowercase(), StringFn.STRFN_LOWER, "big", 13)
    _string_fn(col("big").str.len_chars(), StringFn.STRFN_LENGTH, "big", 5)


def test_string_tests() raises:
    _string_op(col("city").str.starts_with("Pa"), StringOp.STR_STARTS_WITH, "Pa")
    _string_op(col("city").str.ends_with("is"), StringOp.STR_ENDS_WITH, "is")
    _string_op(col("city").str.contains("ar", literal=True), StringOp.STR_CONTAINS, "ar")
    _string_op(col("city").str.contains("", literal=True, strict=False), StringOp.STR_CONTAINS, "")
    _string_op(col("city").str.starts_with(""), StringOp.STR_STARTS_WITH, "")


def test_a_string_test_is_a_filter_predicate() raises:
    var verbs = List[Verb]()
    var p = List[Expr]()
    p.append(col("city").str.ends_with("is"))
    verbs.append(verb(FILTER, p^))
    var plan = _plan(verbs^)
    assert_equal(plan.filter[0].predicate[0].string_op[0].op.value, StringOp.STR_ENDS_WITH)


def _truncate(every: String, column: String, unit: Int) raises:
    var t = _typed(col(column).dt.truncate(every))
    assert_equal(t.expr.extract[0].unit.value, unit)
    assert_equal(t.expr.extract[0].child[0].col_ref.value().name, column)
    var input = _typed(col(column)).field.copy()
    assert_equal(t.field.name, "date_trunc")
    assert_equal(t.field.arrow_type_id, input.arrow_type_id)
    assert_equal(t.field.dtype_code.value, input.dtype_code.value)
    assert_equal(t.field.nullable, input.nullable)


def test_truncate_is_the_extract_of_its_unit_and_keeps_the_type() raises:
    var columns: List[String] = ["day", "at", "ts"]
    for column in columns:
        _truncate("1d", column, ExtractField.EXTRACT_TRUNC_DAY)
        _truncate("1w", column, ExtractField.EXTRACT_TRUNC_WEEK)
        _truncate("1mo", column, ExtractField.EXTRACT_TRUNC_MONTH)
    assert_false(_typed(col("day").dt.truncate("1w")).field.nullable)


def test_output_names_and_spelling() raises:
    assert_equal(output_name(col("city").str.to_uppercase()), "city")
    assert_equal(output_name(col("day").dt.truncate("1mo")), "day")
    assert_equal(output_name(col("city").str.len_chars().alias("n")), "n")
    assert_equal(item(col("city").str.len_chars(), _fields()).field.name, "city")
    assert_equal(describe(col("city").str.to_lowercase()), 'col("city").str.to_lowercase()')
    assert_equal(describe(col("city").str.to_uppercase()), 'col("city").str.to_uppercase()')
    assert_equal(describe(col("city").str.len_chars()), 'col("city").str.len_chars()')
    assert_equal(describe(col("city").str.starts_with("a")), 'col("city").str.starts_with("a")')
    assert_equal(describe(col("city").str.ends_with("a")), 'col("city").str.ends_with("a")')
    assert_equal(describe(col("city").str.contains("a", literal=True)), 'col("city").str.contains("a", literal=True)')
    assert_equal(describe(col("city").str.contains("a")), 'col("city").str.contains("a")')
    assert_equal(describe(col("day").dt.truncate("1w")), 'col("day").dt.truncate("1w")')
    var verbs = List[Verb]()
    var items = List[Expr]()
    items.append(col("city").str.to_lowercase())
    items.append(col("day").dt.truncate("1mo").alias("month"))
    verbs.append(verb(SELECT, items^))
    var plan = _plan(verbs^)
    var names = String("")
    for f in plan.output_schema.value().fields:
        names += f.name + ":" + String(f.arrow_type_id) + " "
    assert_equal(names, "city:13 month:15 ")


def _stripped(e: Expr, pattern: String) raises:
    var t = _typed(e)
    assert_equal(t.expr.regexp[0].op.value, RegexpOp.REGEXP_REPLACE)
    assert_equal(t.expr.regexp[0].child[0].col_ref.value().name, "city")
    assert_equal(t.expr.regexp[0].pattern, pattern)
    assert_equal(t.expr.regexp[0].replacement, "")
    assert_equal(t.expr.regexp[0].flags, "g")
    assert_equal(t.field.name, "regexp")
    assert_equal(t.field.arrow_type_id, 13)
    assert_true(t.field.nullable)


def test_strip_chars_is_a_replace_of_a_run_of_the_characters() raises:
    _stripped(col("city").str.strip_chars("xy"), "^(?:x|y)+|(?:x|y)+$")
    _stripped(col("city").str.strip_chars_start("xy"), "^(?:x|y)+")
    _stripped(col("city").str.strip_chars_end("xy"), "(?:x|y)+$")
    # Each character once, an operator escaped, a two-byte letter whole.
    _stripped(col("city").str.strip_chars("x.x|é"), "^(?:x|\\.|\\||é)+|(?:x|\\.|\\||é)+$")
    var white = String(
        "(?:\t|\n|" + chr(0x0B) + "|" + chr(0x0C) + "|\r| |" + chr(0x85) + "|" + chr(0xA0) + "|" + chr(0x1680)
    )
    for cp in range(0x2000, 0x200B):
        white += "|" + chr(cp)
    white += "|" + chr(0x2028) + "|" + chr(0x2029) + "|" + chr(0x202F) + "|" + chr(0x205F) + "|" + chr(0x3000) + ")+"
    _stripped(col("city").str.strip_chars(), "^" + white + "|" + white + "$")
    _stripped(col("city").str.strip_chars_start(), "^" + white)
    _stripped(col("city").str.strip_chars_end(), white + "$")
    # An empty set strips nothing: the input itself.
    var same = _typed(col("city").str.strip_chars(""))
    assert_equal(same.expr.col_ref.value().name, "city")
    assert_equal(output_name(col("city").str.strip_chars()), "city")
    assert_equal(describe(col("city").str.strip_chars()), 'col("city").str.strip_chars()')
    assert_equal(describe(col("city").str.strip_chars_start("x")), 'col("city").str.strip_chars_start("x")')
    assert_equal(describe(col("city").str.strip_chars_end("x")), 'col("city").str.strip_chars_end("x")')


def _null_arm(t: Typed, i: Int, column: String) raises:
    var arm = t.expr.when[0].cases[i].copy()
    assert_equal(arm.condition[0].unary_op[0].op.value, UnaryOp.UN_IS_NULL)
    assert_equal(arm.condition[0].unary_op[0].child[0].col_ref.value().name, column)
    assert_equal(arm.result[0].col_ref.value().name, column)


def test_plus_of_strings_is_a_concat_null_where_an_operand_is() raises:
    var both = _typed(col("city") + col("big"))
    assert_equal(len(both.expr.when[0].cases), 2)
    _null_arm(both, 0, "city")
    _null_arm(both, 1, "big")
    var joined = both.expr.when[0].default_expr[0].string_fn_n[0].copy()
    assert_equal(joined.op.value, StringFnN.STRFNN_CONCAT)
    assert_equal(joined.args[0].col_ref.value().name, "city")
    assert_equal(joined.args[1].col_ref.value().name, "big")
    assert_equal(both.field.name, "case")
    assert_equal(both.field.arrow_type_id, 13)
    assert_true(both.field.nullable)
    var right = _typed(col("city") + "-")
    assert_equal(len(right.expr.when[0].cases), 1)
    _null_arm(right, 0, "city")
    assert_equal(right.expr.when[0].default_expr[0].string_fn_n[0].args[1].literal.value().string_val, "-")
    var left = _typed(">" + col("city"))
    assert_equal(len(left.expr.when[0].cases), 1)
    _null_arm(left, 0, "city")
    assert_equal(left.expr.when[0].default_expr[0].string_fn_n[0].args[0].literal.value().string_val, ">")
    var literals = _typed(lit("a") + "b")
    assert_equal(literals.expr.string_fn_n[0].op.value, StringFnN.STRFNN_CONCAT)
    assert_equal(literals.field.name, "string_fn_n")
    assert_equal(output_name(col("city") + col("big")), "city")


def test_string_refusals() raises:
    var regex = String(
        "str.contains: a regular expression pattern is not supported yet; "
        "match the text itself with str.contains(pattern, literal=True)"
    )
    _unsupported(col("city").str.contains("a.c"), regex)
    _unsupported(col("city").str.contains("a", literal=False), regex)
    # Refused before the input is typed, as Python refuses it when built.
    _unsupported(col("nope").str.contains("a"), regex)
    _unsupported(col("n").str.to_lowercase(), "str.to_lowercase needs a String expression, and this one is of type int64")
    _unsupported(col("ok").str.to_uppercase(), "str.to_uppercase needs a String expression, and this one is of type bool")
    _unsupported(col("day").str.len_chars(), "str.len_chars needs a String expression, and this one is of type date32")
    _unsupported(col("n").str.starts_with("1"), "str.starts_with needs a String expression, and this one is of type int64")
    _unsupported(col("n").str.ends_with("1"), "str.ends_with needs a String expression, and this one is of type int64")
    _unsupported(
        col("n").str.contains("1", literal=True), "str.contains needs a String expression, and this one is of type int64"
    )
    _unsupported(
        (col("n") + 1).str.to_lowercase(), "str.to_lowercase needs a String expression, and this one is of type int64"
    )
    _unsupported(col("n").str.strip_chars(), "str.strip_chars needs a String expression, and this one is of type int64")
    _unsupported(
        col("n").str.strip_chars_start("x"), "str.strip_chars_start needs a String expression, and this one is of type int64"
    )
    _unsupported(col("ok").str.strip_chars_end(), "str.strip_chars_end needs a String expression, and this one is of type bool")
    _unsupported(
        col("city") + col("n"), '(col("city") + col("n")): + joins two String expressions, not String and Int64'
    )
    _unsupported(col("n") + "x", '(col("n") + "x"): + joins two String expressions, not Int64 and String')
    var missing = _refusal(col("nope").str.to_lowercase())
    assert_equal(missing.code.value(), "COLUMN_NOT_FOUND")


def test_truncate_refusals() raises:
    var listed = String("'1d', '1w' or '1mo'")
    var multiples: List[String] = ["2d", "3mo", "10w", "0d", "01d"]
    for every in multiples:
        _unsupported(
            col("day").dt.truncate(every),
            "dt.truncate: every='" + every
            + "' is a multiple of a unit, and the plan cuts to one whole day, week or month: use " + listed,
        )
    var others: List[String] = ["1h", "1q", "1y", "1D", "week", "", "d", "mo", "1m", "x1d"]
    for every in others:
        _unsupported(
            col("day").dt.truncate(every),
            "dt.truncate: every='" + every + "' is not a duration this release truncates to: use " + listed,
        )
    _unsupported(
        col("day").dt.truncate("a'b"),
        "dt.truncate: every=\"a'b\" is not a duration this release truncates to: use " + listed,
    )
    # Refused before the input is typed, as Python refuses it when built.
    _unsupported(
        col("nope").dt.truncate("1h"),
        "dt.truncate: every='1h' is not a duration this release truncates to: use " + listed,
    )
    _unsupported(col("n").dt.truncate("1d"), "dt.truncate needs a Date or a Datetime expression, and this one is of type int64")
    _unsupported(col("city").dt.truncate("1d"), "dt.truncate needs a Date or a Datetime expression, and this one is of type string")
    _unsupported(col("ms").dt.truncate("1d"), "dt.truncate needs a Date or a Datetime expression, and this one is of type date64")
    _unsupported(
        col("zoned").dt.truncate("1d"),
        "dt.truncate of a Datetime with the time zone UTC is not supported: polars truncates it by the "
        + "local day, which the plan does not compute",
    )
    var missing = _refusal(col("nope").dt.truncate("1d"))
    assert_equal(missing.code.value(), "COLUMN_NOT_FOUND")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
