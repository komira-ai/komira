"""komira's row and NULL verbs as a plan, built over a hand-made Parquet
source with no library.

What it holds:
- is_null and is_not_null are a unary operator over their input, Boolean and
  never NULL, named after their input;
- fill_null is a CASE of its branches' work type: an Int literal beside an
  Int64 column stays Int64, beside a Float64 column becomes a Float64
  literal; an Int64 column with a Float64 literal is cast to Float64; an
  Int32 column is computed as Int64 and cast back to Int32, a Float32 one
  as Float64 and cast back to Float32 unless an Int32 or Int64 makes it
  Float64; a column filled with a column of its own type keeps that type; an
  Int literal outside Int32, above or below, is an Int64; strings stay
  strings, a string CASE of its fill's string type; a literal's output name
  is "literal";
- cast is a WireCast to its target, a float (Float32 or Float64) truncated
  first to become an integer and not to become a float, every narrower
  integer widened, `strict=False` a TRY_CAST and nullable; a cast to the
  input's own type (or a large string to a string) is the input itself;
- drop_nulls is a Filter of `is_not_null` over every column or the subset,
  and nothing over an empty subset;
- unique over every column with `keep="any"` is a Distinct, also when the
  subset names every column in another order, and it drops a Sort just under
  it; over a subset it is a row_number window ordered by the subset's first
  column, and with `keep="none"` a count window over a column of 1, each
  under a Filter of 1 and the Project of the frame's columns; the window's
  columns take a name no column has;
- is_between is the comparisons it stands for joined by `&`, the same plan as
  the hand-written ones for each `closed` ("both", "left", "right", "none"),
  with an Int, Float64, String or Expr for either bound, named after its
  input; another `closed` is refused by name with the four allowed;
- every refusal by name, with its exact message, code and stage: fill_null
  with no value, with a strategy or a limit, of strings and numbers, of a
  Boolean; a dtype cast does not take, a cast the engine does not run (from
  bool, from date32, from uint32 to int32, from int8 to string, from a type
  with no name here);
  unique with maintain_order, an
  unknown keep, keep "first" and "last", a subset column named twice or not
  there; drop_nulls of a column that is not there.
"""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import col, lit
from komira._build import build
from komira._plan import (
    DROP_NULLS,
    Options,
    SORT,
    Typed,
    UNIQUE,
    Verb,
    WITH_COLUMNS,
    describe,
    encode,
    field,
    output_name,
    scalar,
    verb,
)
from komira.expr import Expr
from komira_error import KomiraError, Stage
from plan_proto.plan import WireField, WireParquetSource, WirePlan, WirePlanEnvelope, WireSchema
from plan_proto.plan_vocabulary import BinaryOp, UnaryOp, WindowFn
from proto_codec import decode_proto, encode_proto


def _fields() -> List[WireField]:
    var f = List[WireField]()
    f.append(field("city", 13, 0, True))
    f.append(field("fare", 12, 12, True))
    f.append(field("n", 5, 5, True))
    f.append(field("ok", 1, 1, True))
    f.append(field("small", 4, 4, False))
    f.append(field("day", 15, 0, True))
    f.append(field("big", 26, 0, True))
    f.append(field("u", 8, 8, True))
    f.append(field("b", 2, 2, True))
    f.append(field("f32", 11, 11, True))
    f.append(field("nest", 20, 0, True))
    f.append(field("i16", 3, 3, True))
    f.append(field("u8", 6, 6, True))
    f.append(field("u16", 7, 7, True))
    return f^


def _source(var fields: List[WireField]) raises -> WireParquetSource:
    var src = decode_proto[WireParquetSource](List[UInt8]())
    src.paths.append("/data/t.parquet")
    src.schema = WireSchema(fields^, List[String](), List[String]())
    return src^


def _plan(var verbs: List[Verb], var fields: List[WireField] = _fields()) raises -> WirePlan:
    var env = decode_proto[WirePlanEnvelope](encode(build(_source(fields^), verbs)))
    return env.plan.value().copy()


def _names(p: WirePlan) -> String:
    var out = String("")
    for f in p.output_schema.value().fields:
        out += f.name + ":" + String(f.arrow_type_id) + ("?" if f.nullable else "") + " "
    return out


def _typed(e: Expr) raises -> Typed:
    return scalar(e, _fields())


def _scalar_refusal(e: Expr) -> KomiraError:
    try:
        _ = scalar(e, _fields())
    except err:
        return err^
    return KomiraError(Stage.RUNTIME, "typed")


def _refusal(var verbs: List[Verb]) raises -> KomiraError:
    var source = _source(_fields())
    try:
        _ = build(source^, verbs)
    except err:
        return err^
    return KomiraError(Stage.RUNTIME, "built")


def _rows(kind: Int, var subset: Optional[List[String]], keep: String = "any", maintain_order: Bool = False) -> List[Verb]:
    var verbs = List[Verb]()
    verbs.append(verb(kind, List[Expr](), options=Options(subset^, keep, maintain_order)))
    return verbs^


def _check(e: KomiraError, code: String, message: String) raises:
    assert_equal(e.code.value(), code)
    assert_equal(String(e), message)
    assert_true(e.stage == (Stage.SETUP if code == "ARGUMENT_INVALID" else Stage.BIND))


def test_is_null_and_is_not_null() raises:
    var t = _typed(col("fare").is_null())
    assert_equal(t.expr.unary_op[0].op.value, UnaryOp.UN_IS_NULL)
    assert_equal(t.expr.unary_op[0].child[0].col_ref.value().name, "fare")
    assert_equal(t.field.arrow_type_id, 1)
    assert_false(t.field.nullable)
    t = _typed(col("n").is_not_null())
    assert_equal(t.expr.unary_op[0].op.value, UnaryOp.UN_IS_NOT_NULL)
    assert_equal(output_name(col("n").is_not_null()), "n")
    assert_equal(describe(col("n").is_null()), 'col("n").is_null()')
    assert_equal(describe(col("n").is_not_null()), 'col("n").is_not_null()')


def test_fill_null_types() raises:
    # An Int beside Int64: an Int64 CASE, its literal as it is.
    var t = _typed(col("n").fill_null(0))
    assert_equal(t.field.arrow_type_id, 5)
    assert_true(t.field.nullable)
    var w = t.expr.when[0].copy()
    assert_equal(w.cases[0].condition[0].unary_op[0].op.value, UnaryOp.UN_IS_NULL)
    assert_equal(w.cases[0].result[0].literal.value().int_val, 0)
    assert_equal(w.default_expr[0].col_ref.value().name, "n")
    # An Int beside Float64: the literal is a Float64.
    t = _typed(col("fare").fill_null(2))
    assert_equal(t.field.arrow_type_id, 12)
    assert_equal(t.expr.when[0].cases[0].result[0].literal.value().float_val, 2.0)
    # A Float64 beside Int64: the column is cast to Float64.
    t = _typed(col("n").fill_null(0.5))
    assert_equal(t.field.arrow_type_id, 12)
    assert_equal(t.expr.when[0].default_expr[0].cast[0].target_arrow_type_id, 12)
    # An Int32 column: computed as Int64, cast back to Int32.
    t = _typed(col("small").fill_null(7))
    assert_equal(t.field.arrow_type_id, 4)
    assert_equal(t.expr.cast[0].target_arrow_type_id, 4)
    assert_equal(t.expr.cast[0].child[0].when[0].default_expr[0].cast[0].target_arrow_type_id, 5)
    # A Float32 column with a Float64 literal stays Float32; with an Int64
    # column it is Float64.
    t = _typed(col("f32").fill_null(1.5))
    assert_equal(t.field.arrow_type_id, 11)
    assert_equal(t.expr.cast[0].child[0].when[0].default_expr[0].cast[0].target_arrow_type_id, 12)
    assert_equal(_typed(col("f32").fill_null(col("n"))).field.arrow_type_id, 12)
    # A column filled with a column: Int32 with Int32 stays Int32 (computed
    # as Int64), Float32 with Float32 stays Float32, Float64 with Float64
    # stays Float64; Float32 with Int32 or Int64, or Int64 with Float64, is
    # Float64.
    t = _typed(col("small").fill_null(col("small")))
    assert_equal(t.field.arrow_type_id, 4)
    assert_equal(t.expr.cast[0].child[0].when[0].default_expr[0].cast[0].target_arrow_type_id, 5)
    assert_equal(_typed(col("f32").fill_null(col("f32"))).field.arrow_type_id, 11)
    assert_equal(_typed(col("fare").fill_null(col("fare"))).field.arrow_type_id, 12)
    assert_equal(_typed(col("f32").fill_null(col("small"))).field.arrow_type_id, 12)
    assert_equal(_typed(col("n").fill_null(col("f32"))).field.arrow_type_id, 12)
    assert_equal(_typed(col("n").fill_null(col("fare"))).field.arrow_type_id, 12)
    # An Int literal outside Int32, above or below it, is an Int64: the Int32
    # column becomes one.
    assert_equal(_typed(col("small").fill_null(1 << 40)).field.arrow_type_id, 5)
    assert_equal(_typed(col("small").fill_null(-(1 << 40))).field.arrow_type_id, 5)
    # Strings stay strings, a large string too.
    assert_equal(_typed(col("city").fill_null("none")).field.arrow_type_id, 13)
    assert_equal(_typed(col("big").fill_null(col("city"))).field.arrow_type_id, 13)
    # A string CASE is typed by its fill.
    assert_equal(_typed(col("city").fill_null(col("big"))).field.arrow_type_id, 26)
    assert_equal(output_name(col("n").fill_null(0)), "n")
    assert_equal(output_name(lit(1.5).fill_null(0)), "literal")
    assert_equal(output_name(lit(True).is_null()), "literal")
    assert_equal(describe(col("n").fill_null(0)), 'col("n").fill_null(0)')
    assert_equal(describe(col("n").fill_null()), 'col("n").fill_null()')


def test_fill_null_refusals() raises:
    _check(_scalar_refusal(col("n").fill_null()), "ARGUMENT_INVALID", "fill_null needs a value")
    var strategy = String(
        "fill_null: strategy= and limit= fill from neighbouring rows, which a plan does not order; fill with a"
        + " value: fill_null(value)"
    )
    _check(_scalar_refusal(col("n").fill_null(strategy=String("forward"))), "EXPRESSION_UNSUPPORTED", strategy)
    _check(_scalar_refusal(col("n").fill_null(lit(0), limit=1)), "EXPRESSION_UNSUPPORTED", strategy)
    _check(
        _scalar_refusal(col("city").fill_null(0)),
        "EXPRESSION_UNSUPPORTED",
        "fill_null: the branches mix strings and numbers; cast them to one type first",
    )
    _check(
        _scalar_refusal(col("ok").fill_null(lit(True))),
        "EXPRESSION_UNSUPPORTED",
        "fill_null: a branch of type bool is not supported yet; the branches must be numbers (int32, int64,"
        + " float32, float64) or strings",
    )
    _check(
        _scalar_refusal(col("city").fill_null(col("day"))),
        "EXPRESSION_UNSUPPORTED",
        "fill_null: a branch of type date32 is not supported yet; the branches must be numbers (int32, int64,"
        + " float32, float64) or strings",
    )


def _wire(e: Expr) raises -> String:
    """The bytes of `e`'s plan, as text to compare."""
    var out = String("")
    for b in encode_proto(_typed(e).expr):
        out += String(b) + ","
    return out


def test_is_between_is_its_comparisons_joined_by_and() raises:
    var x = col("n")
    assert_equal(_wire(x.is_between(10, 25)), _wire((x >= 10) & (x <= 25)))
    assert_equal(_wire(x.is_between(10, 25, closed="both")), _wire((x >= 10) & (x <= 25)))
    assert_equal(_wire(x.is_between(10, 25, closed="left")), _wire((x >= 10) & (x < 25)))
    assert_equal(_wire(x.is_between(10, 25, closed="right")), _wire((x > 10) & (x <= 25)))
    assert_equal(_wire(x.is_between(10, 25, closed="none")), _wire((x > 10) & (x < 25)))
    # Each kind of bound is the literal or expression the comparison takes.
    assert_equal(_wire(x.is_between(9.5, 19.5)), _wire((x >= 9.5) & (x <= 19.5)))
    assert_equal(_wire(x.is_between(1, 2.5)), _wire((x >= 1) & (x <= 2.5)))
    assert_equal(_wire(x.is_between(0.5, 3)), _wire((x >= 0.5) & (x <= 3)))
    assert_equal(_wire(col("city").is_between("a", "m")), _wire((col("city") >= "a") & (col("city") <= "m")))
    assert_equal(_wire(col("city").is_between("a", col("city"))), _wire((col("city") >= "a") & (col("city") <= col("city"))))
    assert_equal(_wire(x.is_between(col("small"), col("fare"))), _wire((x >= col("small")) & (x <= col("fare"))))
    assert_equal(_wire(x.is_between(col("small"), 7)), _wire((x >= col("small")) & (x <= 7)))
    assert_equal(_wire(x.is_between(1.5, col("fare"))), _wire((x >= 1.5) & (x <= col("fare"))))
    assert_equal(_wire(x.is_between(col("small"), 7.5)), _wire((x >= col("small")) & (x <= 7.5)))
    assert_equal(_wire(x.is_between(3, col("fare"))), _wire((x >= 3) & (x <= col("fare"))))
    assert_equal(_wire(x.is_between("a", "m")), _wire((x >= "a") & (x <= "m")))
    assert_equal(_wire(x.is_between(1, "m")), _wire((x >= 1) & (x <= "m")))
    assert_equal(_wire(x.is_between(1.5, "m")), _wire((x >= 1.5) & (x <= "m")))
    assert_equal(_wire(x.is_between("a", 5)), _wire((x >= "a") & (x <= 5)))
    assert_equal(_wire(x.is_between("a", 5.5)), _wire((x >= "a") & (x <= 5.5)))
    assert_equal(_wire(x.is_between(col("small"), "m")), _wire((x >= col("small")) & (x <= "m")))
    assert_equal(_wire(x.is_between("a", col("small"))), _wire((x >= "a") & (x <= col("small"))))
    assert_equal(_wire(x.is_between(2, 5.5)), _wire((x >= 2) & (x <= 5.5)))
    assert_equal(_wire(x.is_between(2.5, 5)), _wire((x >= 2.5) & (x <= 5)))
    var t = _typed(x.is_between(10, 25))
    assert_equal(t.expr.binary_op[0].op.value, BinaryOp.BIN_AND)
    assert_equal(t.field.arrow_type_id, 1)
    assert_equal(output_name(x.is_between(10, 25)), "n")
    assert_equal(output_name(x.is_between(10, 25).alias("inside")), "inside")
    assert_equal(describe(x.is_between(10, 25)), 'col("n").is_between(10, 25, closed="both")')


def test_is_between_refuses_another_closed() raises:
    var message = String("is_between: closed='{}' is not supported; use one of: both, left, right, none")
    _check(
        _scalar_refusal(col("n").is_between(10, 25, closed="neither")),
        "EXPRESSION_UNSUPPORTED",
        message.replace("{}", "neither"),
    )
    _check(_scalar_refusal(col("n").is_between(10, 25, closed="Both")), "EXPRESSION_UNSUPPORTED", message.replace("{}", "Both"))
    _check(_scalar_refusal(col("n").is_between(10, 25, closed="")), "EXPRESSION_UNSUPPORTED", message.replace("{}", ""))


def test_cast() raises:
    var t = _typed(col("n").cast("float64"))
    assert_equal(t.expr.cast[0].target_arrow_type_id, 12)
    assert_equal(t.expr.cast[0].target_dtype_code.value, 12)
    assert_false(t.expr.cast[0].try_cast)
    assert_equal(t.expr.cast[0].child[0].col_ref.value().name, "n")
    assert_equal(t.field.arrow_type_id, 12)
    assert_true(t.field.nullable)
    # A float to an integer is truncated first.
    t = _typed(col("fare").cast("int32"))
    assert_equal(t.expr.cast[0].child[0].unary_op[0].op.value, UnaryOp.UN_TRUNC)
    assert_equal(t.field.arrow_type_id, 4)
    # strict=False is a TRY_CAST, nullable over a column that is not.
    t = _typed(col("small").cast("string", strict=False))
    assert_true(t.expr.cast[0].try_cast)
    assert_equal(t.expr.cast[0].target_dtype_code.value, 0)
    assert_true(t.field.nullable)
    assert_false(_typed(col("small").cast("int64")).field.nullable)
    # A Float32 becomes an integer truncated too; a float to a float is not
    # truncated.
    t = _typed(col("f32").cast("int64"))
    assert_equal(t.expr.cast[0].child[0].unary_op[0].op.value, UnaryOp.UN_TRUNC)
    assert_equal(t.field.arrow_type_id, 5)
    t = _typed(col("fare").cast("float32"))
    assert_equal(t.expr.cast[0].child[0].col_ref.value().name, "fare")
    assert_equal(t.field.arrow_type_id, 11)
    # A narrower integer widens, uint32 to int64 too; a string becomes a
    # number.
    assert_equal(_typed(col("b").cast("float32")).field.arrow_type_id, 11)
    assert_equal(_typed(col("i16").cast("int64")).field.arrow_type_id, 5)
    assert_equal(_typed(col("u8").cast("int32")).field.arrow_type_id, 4)
    assert_equal(_typed(col("u16").cast("float64")).field.arrow_type_id, 12)
    assert_equal(_typed(col("u").cast("int64")).field.arrow_type_id, 5)
    assert_equal(_typed(col("city").cast("int64")).field.arrow_type_id, 5)
    # The input's own type, or a large string to a string, is the input.
    assert_equal(_typed(col("ok").cast("bool")).expr.col_ref.value().name, "ok")
    assert_equal(_typed(col("big").cast("string")).field.arrow_type_id, 26)
    assert_equal(output_name(col("n").cast("string")), "n")
    assert_equal(describe(col("n").cast("string")), 'col("n").cast("string")')


def test_cast_refusals() raises:
    _check(
        _scalar_refusal(col("n").cast("Int64")),
        "EXPRESSION_UNSUPPORTED",
        "cast: the dtype 'Int64' is not supported; use one of: bool, float32, float64, int16, int32, int64, int8,"
        + " string, uint16, uint32, uint64, uint8",
    )
    _check(
        _scalar_refusal(col("ok").cast("int64")),
        "EXPRESSION_UNSUPPORTED",
        "cast: a cast from bool to int64 is not supported yet",
    )
    _check(
        _scalar_refusal(col("n").cast("bool")),
        "EXPRESSION_UNSUPPORTED",
        "cast: a cast from int64 to bool is not supported yet",
    )
    _check(
        _scalar_refusal(col("day").cast("string")),
        "EXPRESSION_UNSUPPORTED",
        "cast: a cast from date32 to string is not supported yet",
    )
    _check(
        _scalar_refusal(col("u").cast("int32")),
        "EXPRESSION_UNSUPPORTED",
        "cast: a cast from uint32 to int32 is not supported yet",
    )
    _check(
        _scalar_refusal(col("b").cast("string")),
        "EXPRESSION_UNSUPPORTED",
        "cast: a cast from int8 to string is not supported yet",
    )
    _check(
        _scalar_refusal(col("big").cast("uint8")),
        "EXPRESSION_UNSUPPORTED",
        "cast: a cast from large_string to uint8 is not supported yet",
    )
    _check(
        _scalar_refusal(col("nest").cast("string")),
        "EXPRESSION_UNSUPPORTED",
        "cast: a cast from arrow type 20 to string is not supported yet",
    )


def test_drop_nulls_is_a_filter() raises:
    var two = List[String]()
    two.append("fare")
    two.append("n")
    var p = _plan(_rows(DROP_NULLS, two^))
    assert_equal(p._oneof0_case, 2)
    var pred = p.filter[0].predicate[0].copy()
    assert_equal(pred.binary_op[0].left[0].unary_op[0].op.value, UnaryOp.UN_IS_NOT_NULL)
    assert_equal(pred.binary_op[0].left[0].unary_op[0].child[0].col_ref.value().name, "fare")
    assert_equal(pred.binary_op[0].right[0].unary_op[0].child[0].col_ref.value().name, "n")
    assert_equal(_names(p), _names(_plan(List[Verb]())))
    # Every column: one is_not_null per column.
    var every = _plan(_rows(DROP_NULLS, None)).filter[0].predicate[0].copy()
    var count = 1
    while every._oneof0_case == 4:
        count += 1
        var left = every.binary_op[0].left[0].copy()
        every = left^
    assert_equal(count, len(_fields()))
    # An empty subset keeps every row: the scan itself.
    assert_equal(_plan(_rows(DROP_NULLS, List[String]()))._oneof0_case, 1)
    var missing = List[String]()
    missing.append("nosuch")
    _check(
        _refusal(_rows(DROP_NULLS, missing^)),
        "COLUMN_NOT_FOUND",
        'column "nosuch" not found; the columns are: city, fare, n, ok, small, day, big, u, b, f32, nest, i16, u8, u16',
    )


def test_unique_over_every_column_is_a_distinct() raises:
    var p = _plan(_rows(UNIQUE, None))
    assert_equal(p._oneof0_case, 8)
    assert_false(p.distinct[0].has_columns)
    assert_equal(_names(p), _names(_plan(List[Verb]())))
    # The subset in another order is every column too; a sort under it goes.
    var fields = List[WireField]()
    fields.append(field("a", 5, 5, True))
    fields.append(field("b", 13, 0, True))
    var verbs = List[Verb]()
    var by = List[String]()
    by.append("a")
    verbs.append(verb(SORT, List[Expr](), by^))
    var both = List[String]()
    both.append("b")
    both.append("a")
    verbs.append(verb(UNIQUE, List[Expr](), options=Options(both^, "any", False)))
    p = _plan(verbs^, fields^)
    assert_equal(p._oneof0_case, 8)
    assert_equal(p.distinct[0].child[0]._oneof0_case, 1)


def test_unique_over_a_subset_is_a_window() raises:
    var fields = List[WireField]()
    fields.append(field("a", 5, 5, True))
    fields.append(field("b", 13, 0, True))
    fields.append(field("__komira_win_0", 5, 5, True))
    var subset = List[String]()
    subset.append("b")
    var p = _plan(_rows(UNIQUE, subset.copy()), fields.copy())
    assert_equal(p._oneof0_case, 3)
    assert_equal(_names(p), "a:5? b:13? __komira_win_0:5? ")
    var f = p.project[0].child[0].filter[0].copy()
    assert_equal(f.predicate[0].binary_op[0].left[0].col_ref.value().name, "___komira_win_0")
    assert_equal(f.predicate[0].binary_op[0].right[0].literal.value().int_val, 1)
    var w = f.child[0].partition_by[0].copy()
    assert_equal(w.partition_keys[0], "b")
    assert_equal(w.order_keys[0], "b")
    assert_false(w.descending[0])
    assert_equal(len(w.nulls_first), 0)
    var e = w.partition_exprs[0].copy()
    assert_equal(e.func.value, WindowFn.PF_ROW_NUMBER)
    assert_equal(e.alias_name, "___komira_win_0")
    assert_equal(e.frame.value().end_tag.value, 3)
    assert_equal(_names(f.child[0]), "a:5? b:13? __komira_win_0:5? ___komira_win_0:5 ")
    # keep="none": a count of a column of 1 over the whole partition.
    p = _plan(_rows(UNIQUE, subset^, "none"), fields^)
    w = p.project[0].child[0].filter[0].child[0].partition_by[0].copy()
    assert_equal(w.partition_exprs[0].func.value, WindowFn.PF_COUNT)
    assert_equal(w.partition_exprs[0].column, "__komira_arg_0")
    assert_equal(w.partition_exprs[0].alias_name, "__komira_win_1")
    assert_equal(len(w.order_keys), 0)
    assert_equal(w.partition_exprs[0].frame.value().end_tag.value, 5)
    assert_equal(w.child[0]._oneof0_case, 3)
    assert_equal(_names(p), "a:5? b:13? __komira_win_0:5? ")


def test_unique_refusals() raises:
    _check(
        _refusal(_rows(UNIQUE, None, maintain_order=True)),
        "EXPRESSION_UNSUPPORTED",
        "unique: maintain_order=True keeps rows in input order, and a plan has no row order; sort the result instead",
    )
    _check(
        _refusal(_rows(UNIQUE, None, "some")),
        "ARGUMENT_INVALID",
        "unique: keep must be 'any', 'first', 'last' or 'none', not 'some'",
    )
    _check(
        _refusal(_rows(UNIQUE, None, "first")),
        "EXPRESSION_UNSUPPORTED",
        "unique: keep='first' picks a row by row order, which a plan does not have; use keep='any'",
    )
    _check(
        _refusal(_rows(UNIQUE, None, "last")),
        "EXPRESSION_UNSUPPORTED",
        "unique: keep='last' picks a row by row order, which a plan does not have; use keep='any'",
    )
    var twice = List[String]()
    twice.append("n")
    twice.append("n")
    _check(_refusal(_rows(UNIQUE, twice^)), "ARGUMENT_INVALID", "unique: the column 'n' is named more than once")
    var missing = List[String]()
    missing.append("nosuch")
    assert_equal(_refusal(_rows(UNIQUE, missing^)).code.value(), "COLUMN_NOT_FOUND")
    var empty = List[String]()
    _check(_refusal(_rows(UNIQUE, empty^)), "ARGUMENT_INVALID", "unique needs at least one column")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
