"""komira._plan: a LazyFrame's plan, built over a hand-made Parquet source with
no library.

What it holds:
- each expression's output name and its polars spelling in a refusal;
- each expression's wire form and field: a column is its input field, a
  literal its type and not nullable, comparisons and `&`, `|`, `~` bool,
  arithmetic int64 unless a side is float64, an alias renames;
- the plan of each verb: the scan's columns (partition columns after the
  file's), filter (several predicates joined by `&`), select, with_columns
  (a replaced column in its place, a new one after), group_by + agg (an
  Aggregate of `__komira_agg_<i>` slots under the Project that names them, a
  sum made 0 where NULL), a select of aggregates only (one group), sort and
  head, each node with its output schema, in an envelope of version 4;
- the scan of a CSV or JSON binding: its columns in the layout it declares
  (columnar or row), none when it has no schema, and the refusal of a binding
  that declares neither layout (RESULT_NOT_READ);
- a write target: its path, format and codec, in an envelope of version 5;
- every refusal by name, with its exact message: an unknown column, an
  operator over a type it has no rule for, an aggregate outside agg, a
  non-aggregate in agg, a sum, mean, min or max over a type it has no rule
  for, an empty select, filter, agg or sort, a select of literals only or
  mixing aggregates with a literal (beside a column they are broadcast:
  test_windows_plan), two outputs with one name, a negative head.
"""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import col, lit
from komira import len as count_rows
from komira._build import build, build_on
from komira._plan import (
    AGG,
    FILTER,
    HEAD,
    Node,
    SELECT,
    SORT,
    Verb,
    WITH_COLUMNS,
    describe,
    encode,
    field,
    output_name,
    scalar,
    scan_binding,
    verb,
)
from komira._types import ARROW_BOOL, ARROW_FLOAT64, ARROW_INT64, ARROW_LARGE_STRING, ARROW_STRING, type_name
from komira._write_target import write_target
from komira.expr import Expr
from komira_error import KomiraError, Stage
from plan_proto.plan import WireField, WireParquetSource, WirePlan, WirePlanEnvelope, WireScanBinding, WireSchema
from plan_proto.plan_vocabulary import SourceOrientation, WriteCompression, WriteFormat
from proto_codec import decode_proto


def _fields() -> List[WireField]:
    var f = List[WireField]()
    f.append(field("city", ARROW_STRING, 0, True))
    f.append(field("fare", ARROW_FLOAT64, 12, True))
    f.append(field("n", ARROW_INT64, 5, True))
    f.append(field("ok", ARROW_BOOL, 1, True))
    f.append(field("d", 15, 0, True))
    return f^


def _source() raises -> WireParquetSource:
    var src = decode_proto[WireParquetSource](List[UInt8]())
    src.paths.append("/data/t.parquet")
    src.schema = WireSchema(_fields(), List[String](), List[String]())
    return src^


def _plan(var verbs: List[Verb]) raises -> WirePlan:
    var env = decode_proto[WirePlanEnvelope](encode(build(_source(), verbs)))
    assert_equal(Int(env.format_version), 4)
    assert_equal(len(env.udfs), 0)
    return env.plan.value().copy()


def _names(p: WirePlan) -> String:
    var out = String("")
    for f in p.output_schema.value().fields:
        out += f.name + ":" + String(f.arrow_type_id) + ("?" if f.nullable else "") + " "
    return out


def _one(kind: Int, var e: Expr) -> List[Verb]:
    var exprs = List[Expr]()
    exprs.append(e^)
    var verbs = List[Verb]()
    verbs.append(verb(kind, exprs^))
    return verbs^


def _refusal(var verbs: List[Verb]) raises -> KomiraError:
    var source = _source()
    try:
        _ = build(source^, verbs)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "built")


def _scalar_refusal(e: Expr) -> KomiraError:
    try:
        _ = scalar(e, _fields())
    except err:
        return err^
    return KomiraError(Stage.RUNTIME, "typed")


def test_output_names_follow_polars() raises:
    assert_equal(output_name(col("fare")), "fare")
    assert_equal(output_name(col("fare") * 2), "fare")
    assert_equal(output_name(2 * col("fare")), "literal")
    assert_equal(output_name(~col("ok")), "ok")
    assert_equal(output_name(col("fare").sum()), "fare")
    assert_equal(output_name(col("fare").sum().alias("t")), "t")
    assert_equal(output_name(count_rows()), "len")
    assert_equal(output_name(lit("x")), "literal")


def test_refusals_spell_the_expression() raises:
    assert_equal(describe(col("a")), 'col("a")')
    assert_equal(describe(lit(1)), "1")
    assert_equal(describe(lit(1.5)), "1.5")
    assert_equal(describe(lit("x")), '"x"')
    assert_equal(describe(lit(True)), "true")
    assert_equal(describe(lit(False)), "false")
    assert_equal(describe(~col("ok")), '~col("ok")')
    assert_equal(describe(col("a").alias("b")), 'col("a").alias("b")')
    assert_equal(describe(count_rows()), "len()")
    assert_equal(describe(col("a").sum()), 'col("a").sum()')
    assert_equal(describe(col("a").mean()), 'col("a").mean()')
    assert_equal(describe(col("a").min()), 'col("a").min()')
    assert_equal(describe(col("a").max()), 'col("a").max()')
    assert_equal(describe(col("a").count()), 'col("a").count()')
    assert_equal(describe(col("a") == 1), '(col("a") == 1)')
    assert_equal(describe(col("a") != 1), '(col("a") != 1)')
    assert_equal(describe(col("a") < 1), '(col("a") < 1)')
    assert_equal(describe(col("a") <= 1), '(col("a") <= 1)')
    assert_equal(describe(col("a") > 1), '(col("a") > 1)')
    assert_equal(describe(col("a") >= 1), '(col("a") >= 1)')
    assert_equal(describe(col("a") & col("b")), '(col("a") & col("b"))')
    assert_equal(describe(col("a") | col("b")), '(col("a") | col("b"))')
    assert_equal(describe(col("a") + 1), '(col("a") + 1)')
    assert_equal(describe(col("a") - 1), '(col("a") - 1)')
    assert_equal(describe(col("a") * 1), '(col("a") * 1)')


def test_type_names() raises:
    assert_equal(type_name(field("x", ARROW_BOOL, 1, True)), "Boolean")
    assert_equal(type_name(field("x", ARROW_INT64, 5, True)), "Int64")
    assert_equal(type_name(field("x", ARROW_FLOAT64, 12, True)), "Float64")
    assert_equal(type_name(field("x", ARROW_STRING, 0, True)), "String")
    assert_equal(type_name(field("x", ARROW_LARGE_STRING, 0, True)), "String")
    assert_equal(type_name(field("x", 15, 0, True)), "Arrow type 15")


def _type(e: Expr) raises -> String:
    var t = scalar(e, _fields())
    return t.field.name + ":" + String(t.field.arrow_type_id) + ("?" if t.field.nullable else "")


def test_each_expression_has_its_field() raises:
    assert_equal(_type(col("d")), "d:15?")
    assert_equal(_type(lit(1)), "literal:5")
    assert_equal(_type(lit(1.5)), "literal:12")
    assert_equal(_type(lit("x")), "literal:13")
    assert_equal(_type(lit(True)), "literal:1")
    assert_equal(_type(col("n") + 1), "expr:5?")
    assert_equal(_type(col("n") - 1.5), "expr:12?")
    assert_equal(_type(1.5 * col("n")), "expr:12?")
    assert_equal(_type(col("n") * col("fare")), "expr:12?")
    assert_equal(_type(1 + col("n")), "expr:5?")
    assert_equal(_type(1.5 + col("n")), "expr:12?")
    assert_equal(_type(1 - col("n")), "expr:5?")
    assert_equal(_type(1.5 - col("n")), "expr:12?")
    assert_equal(_type(2 * col("n")), "expr:5?")
    assert_equal(_type(col("n") + col("n")), "expr:5?")
    assert_equal(_type(col("n") + 1.5), "expr:12?")
    assert_equal(_type(col("n") - col("n")), "expr:5?")
    assert_equal(_type(col("n") * 2), "expr:5?")
    assert_equal(_type(col("n") * 2.5), "expr:12?")
    assert_equal(_type(col("city") == "Lyon"), "expr:1?")
    assert_equal(_type(col("n") == 1), "expr:1?")
    assert_equal(_type(col("n") == 1.5), "expr:1?")
    assert_equal(_type(col("ok") == True), "expr:1?")
    assert_equal(_type(col("n") == col("n")), "expr:1?")
    assert_equal(_type(col("n") != 1), "expr:1?")
    assert_equal(_type(col("n") != 1.5), "expr:1?")
    assert_equal(_type(col("city") != "x"), "expr:1?")
    assert_equal(_type(col("ok") != False), "expr:1?")
    assert_equal(_type(col("n") != col("n")), "expr:1?")
    assert_equal(_type(col("n") < 1), "expr:1?")
    assert_equal(_type(col("n") < 1.5), "expr:1?")
    assert_equal(_type(col("city") < "x"), "expr:1?")
    assert_equal(_type(col("n") < col("n")), "expr:1?")
    assert_equal(_type(col("n") <= 1), "expr:1?")
    assert_equal(_type(col("n") <= 1.5), "expr:1?")
    assert_equal(_type(col("city") <= "x"), "expr:1?")
    assert_equal(_type(col("n") <= col("n")), "expr:1?")
    assert_equal(_type(col("n") > 1), "expr:1?")
    assert_equal(_type(col("n") > 1.5), "expr:1?")
    assert_equal(_type(col("city") > "x"), "expr:1?")
    assert_equal(_type(col("n") > col("n")), "expr:1?")
    assert_equal(_type(col("n") >= 1), "expr:1?")
    assert_equal(_type(col("n") >= 1.5), "expr:1?")
    assert_equal(_type(col("city") >= "x"), "expr:1?")
    assert_equal(_type(col("n") >= col("n")), "expr:1?")
    assert_equal(_type(col("ok") & (col("n") > 1)), "expr:1?")
    assert_equal(_type(col("ok") | col("ok")), "expr:1?")
    assert_equal(_type(~col("ok")), "not:1?")
    assert_equal(_type((col("n") + 1).alias("m")), "m:5?")


def test_a_refused_expression_names_itself() raises:
    var e = _scalar_refusal(col("nosuch"))
    assert_true(e.stage == Stage.BIND)
    assert_equal(e.code.value(), "COLUMN_NOT_FOUND")
    assert_equal(String(e), 'column "nosuch" not found; the columns are: city, fare, n, ok, d')
    e = _scalar_refusal(col("city") + 1)
    assert_equal(e.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_equal(String(e), '(col("city") + 1): + joins two String expressions, not String and Int64')
    e = _scalar_refusal(col("n") * col("d"))
    assert_equal(String(e), '(col("n") * col("d")): * computes over Int64 and Float64, not Int64 and Arrow type 15')
    e = _scalar_refusal(col("n") & col("ok"))
    assert_equal(String(e), '(col("n") & col("ok")): & combines Boolean expressions, not Int64 and Boolean')
    e = _scalar_refusal(col("ok") | col("n"))
    assert_equal(String(e), '(col("ok") | col("n")): | combines Boolean expressions, not Boolean and Int64')
    e = _scalar_refusal(~col("n"))
    assert_equal(String(e), '~ negates a Boolean expression; col("n") is Int64')
    e = _scalar_refusal(col("n").sum() + 1)
    assert_equal(String(e), 'col("n").sum() is an aggregate; aggregates go in group_by(...).agg(...), or in a select of aggregates only')
    e = _scalar_refusal(count_rows())
    assert_equal(String(e), "len() is an aggregate; aggregates go in group_by(...).agg(...), or in a select of aggregates only")


def test_a_scan_gives_the_file_columns_then_the_partitions() raises:
    var src = _source()
    src.partition_cols.append(field("year", ARROW_INT64, 5, False))
    var node = build(src^, List[Verb]())
    var env = decode_proto[WirePlanEnvelope](encode(node^))
    var p = env.plan.value().copy()
    assert_equal(p._oneof0_case, 1)
    assert_equal(_names(p), "city:13? fare:12? n:5? ok:1? d:15? year:5 ")
    assert_true(p.scan[0].has_schema)
    assert_equal(len(p.scan[0].schema.value().fields), 6)
    assert_equal(p.scan[0].source_kind.value, 1)
    assert_equal(p.scan[0].source.value()._oneof0_case, 1)
    assert_equal(p.scan[0].source.value().parquet.value().paths[0], "/data/t.parquet")


def test_a_source_without_a_schema_has_no_columns() raises:
    var src = decode_proto[WireParquetSource](List[UInt8]())
    var env = decode_proto[WirePlanEnvelope](encode(build(src^, List[Verb]())))
    assert_equal(len(env.plan.value().output_schema.value().fields), 0)


def _binding(layout: Int) raises -> WireScanBinding:
    var b = decode_proto[WireScanBinding](List[UInt8]())
    b.name = "/data/t.csv"
    b.kind_name = "komira.csv"
    b.orientation = SourceOrientation(layout)
    b.schema = WireSchema(_fields(), List[String](), List[String]())
    return b^


def test_a_binding_scan_reads_its_columns_in_its_layout() raises:
    var layouts: List[Int] = [SourceOrientation.SOURCE_KIND_COLUMNAR, SourceOrientation.SOURCE_KIND_ROW]
    for layout in layouts:
        var env = decode_proto[WirePlanEnvelope](encode(build_on(scan_binding(_binding(layout)), List[Verb]())))
        assert_equal(Int(env.format_version), 4)
        var p = env.plan.value().copy()
        assert_equal(p._oneof0_case, 1)
        assert_equal(_names(p), "city:13? fare:12? n:5? ok:1? d:15? ")
        assert_true(p.scan[0].has_schema)
        assert_equal(p.scan[0].source_kind.value, layout)
        assert_equal(p.scan[0].source.value()._oneof0_case, 2)
        assert_equal(p.scan[0].source.value().binding.value().name, "/data/t.csv")
    var b = _binding(SourceOrientation.SOURCE_KIND_ROW)
    b.schema = None
    var env = decode_proto[WirePlanEnvelope](encode(scan_binding(b^)))
    assert_equal(len(env.plan.value().output_schema.value().fields), 0)


def test_a_binding_with_no_layout_is_refused() raises:
    var why = String("")
    var b = _binding(0)
    try:
        _ = scan_binding(b^)
    except e:
        assert_true(e.stage == Stage.BIND)
        assert_equal(e.code.value(), "RESULT_NOT_READ")
        why = String(e)
    assert_equal(why, "the binding of /data/t.csv declares no columnar or row layout (orientation 0), so its scan cannot be built")


def test_a_write_target_is_carried_by_version_5() raises:
    var verbs = List[Verb]()
    verbs.append(verb(HEAD, List[Expr](), n=2))
    var target = write_target("/out/t.csv", WriteFormat.WFMT_CSV, WriteCompression.WCOMP_GZIP)
    var env = decode_proto[WirePlanEnvelope](encode(build(_source(), verbs), Optional(target^)))
    assert_equal(Int(env.format_version), 5)
    assert_equal(env.plan.value()._oneof0_case, 7)
    var t = env.write_target.value().copy()
    assert_equal(t.path.value(), "/out/t.csv")
    assert_equal(t.format.value, WriteFormat.WFMT_CSV)
    assert_equal(t.codec.value, WriteCompression.WCOMP_GZIP)


def test_filter_joins_its_predicates() raises:
    var exprs = List[Expr]()
    exprs.append(col("n") > 1)
    exprs.append(col("ok"))
    var verbs = List[Verb]()
    verbs.append(verb(FILTER, exprs^))
    var p = _plan(verbs^)
    assert_equal(p._oneof0_case, 2)
    assert_equal(_names(p), "city:13? fare:12? n:5? ok:1? d:15? ")
    var pred = p.filter[0].predicate[0].copy()
    assert_equal(pred._oneof0_case, 4)
    assert_equal(pred.binary_op[0].op.value, 21)
    assert_equal(pred.binary_op[0].left[0].binary_op[0].op.value, 15)
    assert_equal(pred.binary_op[0].right[0].col_ref.value().name, "ok")
    assert_equal(pred.binary_op[0].right[0].col_ref.value().side.value, 1)
    assert_equal(p.filter[0].child[0]._oneof0_case, 1)


def test_a_literal_carries_its_kind_and_time_unit() raises:
    var p = _plan(_one(FILTER, col("city") == "Lyon"))
    var lit_ = p.filter[0].predicate[0].binary_op[0].right[0].literal.value().copy()
    assert_equal(lit_.kind.value, 5)
    assert_equal(lit_.string_val, "Lyon")
    assert_equal(lit_.time_unit.value, 3)
    p = _plan(_one(FILTER, col("n") == 7))
    lit_ = p.filter[0].predicate[0].binary_op[0].right[0].literal.value().copy()
    assert_equal(lit_.kind.value, 1)
    assert_equal(lit_.dtype_code.value, 5)
    assert_equal(Int(lit_.int_val), 7)
    p = _plan(_one(FILTER, col("ok") == True))
    lit_ = p.filter[0].predicate[0].binary_op[0].right[0].literal.value().copy()
    assert_equal(lit_.dtype_code.value, 1)
    assert_true(lit_.bool_val)
    p = _plan(_one(FILTER, col("fare") == 2.5))
    lit_ = p.filter[0].predicate[0].binary_op[0].right[0].literal.value().copy()
    assert_equal(lit_.dtype_code.value, 12)
    assert_equal(lit_.float_val, 2.5)


def test_a_filter_takes_a_boolean_predicate() raises:
    var e = _refusal(_one(FILTER, col("n") + 1))
    assert_equal(e.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_equal(String(e), 'filter keeps the rows where a Boolean expression is true; (col("n") + 1) is Int64')
    var verbs = List[Verb]()
    verbs.append(verb(FILTER, List[Expr]()))
    assert_equal(String(_refusal(verbs^)), "filter needs at least one predicate")


def test_select_names_its_columns() raises:
    var exprs = List[Expr]()
    exprs.append(col("city"))
    exprs.append(col("n") + 1)
    exprs.append((col("fare") * 2).alias("double"))
    var verbs = List[Verb]()
    verbs.append(verb(SELECT, exprs^))
    var p = _plan(verbs^)
    assert_equal(p._oneof0_case, 3)
    assert_equal(_names(p), "city:13? n:5? double:12? ")
    var items = p.project[0].exprs.copy()
    assert_equal(items[0]._oneof0_case, 1)
    assert_equal(items[1]._oneof0_case, 6)
    assert_equal(items[1].alias_[0].name, "n")
    assert_equal(items[2]._oneof0_case, 6)
    assert_equal(items[2].alias_[0].name, "double")
    assert_equal(items[2].alias_[0].child[0]._oneof0_case, 4)


def test_select_refusals() raises:
    var verbs = List[Verb]()
    verbs.append(verb(SELECT, List[Expr]()))
    assert_equal(String(_refusal(verbs^)), "select needs at least one expression")
    var e = _refusal(_one(SELECT, lit(1)))
    assert_equal(e.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_equal(String(e), "select of literals only has no column to give its rows; select a column with them, or use with_columns")
    var exprs = List[Expr]()
    exprs.append(col("n").sum())
    exprs.append(lit(1))
    verbs = List[Verb]()
    verbs.append(verb(SELECT, exprs^))
    assert_equal(String(_refusal(verbs^)), "select mixes aggregates with other expressions; put the aggregates in group_by(...).agg(...)")
    exprs = List[Expr]()
    exprs.append(col("n"))
    exprs.append(col("fare").alias("n"))
    verbs = List[Verb]()
    verbs.append(verb(SELECT, exprs^))
    e = _refusal(verbs^)
    assert_equal(e.code.value(), "NAME_DUPLICATED")
    assert_equal(String(e), 'select: the output name "n" is given twice; rename one with .alias(...)')


def test_with_columns_replaces_in_place_and_adds_after() raises:
    var exprs = List[Expr]()
    exprs.append(col("n") * 2)
    exprs.append(lit(True).alias("flag"))
    var verbs = List[Verb]()
    verbs.append(verb(WITH_COLUMNS, exprs^))
    var p = _plan(verbs^)
    assert_equal(_names(p), "city:13? fare:12? n:5? ok:1? d:15? flag:1 ")
    var items = p.project[0].exprs.copy()
    assert_equal(items[0]._oneof0_case, 1)
    assert_equal(items[2]._oneof0_case, 6)
    assert_equal(items[2].alias_[0].name, "n")
    assert_equal(items[5].alias_[0].name, "flag")
    exprs = List[Expr]()
    exprs.append(col("n"))
    exprs.append(col("fare").alias("n"))
    verbs = List[Verb]()
    verbs.append(verb(WITH_COLUMNS, exprs^))
    assert_equal(String(_refusal(verbs^)), 'with_columns: the output name "n" is given twice; rename one with .alias(...)')


def _agg(var keys: List[String], var aggs: List[Expr]) -> List[Verb]:
    var verbs = List[Verb]()
    verbs.append(verb(AGG, aggs^, keys^))
    return verbs^


def test_group_by_names_its_slots_and_fills_a_sum() raises:
    var aggs = List[Expr]()
    aggs.append(col("n").sum().alias("total"))
    aggs.append(col("fare").sum())
    aggs.append(col("fare").mean().alias("avg"))
    aggs.append(col("fare").min().alias("low"))
    aggs.append(col("n").max())
    aggs.append(col("ok").count().alias("c"))
    aggs.append(count_rows())
    var p = _plan(_agg(["city"], aggs^))
    assert_equal(p._oneof0_case, 3)
    assert_equal(_names(p), "city:13? total:5? fare:12? avg:12? low:12? n:5? c:5 len:5 ")
    var agg = p.project[0].child[0].copy()
    assert_equal(agg._oneof0_case, 4)
    assert_equal(
        _names(agg),
        "city:13? __komira_agg_0:5? __komira_agg_1:12? __komira_agg_2:12? __komira_agg_3:12? __komira_agg_4:5? __komira_agg_5:5 __komira_agg_6:5 ",
    )
    var node = agg.aggregate[0].copy()
    assert_equal(node.group_by[0].col_ref.value().name, "city")
    assert_equal(node.agg_exprs[0].func.value, 1)
    assert_true(node.agg_exprs[0].has_child0)
    assert_equal(node.agg_exprs[0].alias_name, "__komira_agg_0")
    assert_equal(node.agg_exprs[6].func.value, 2)
    assert_false(node.agg_exprs[6].has_child0)
    var total = p.project[0].exprs[1].copy()
    assert_equal(total.alias_[0].name, "total")
    var when = total.alias_[0].child[0].when[0].copy()
    assert_equal(when.cases[0].condition[0].unary_op[0].op.value, 3)
    assert_equal(when.cases[0].result[0].literal.value().dtype_code.value, 5)
    assert_equal(when.default_expr[0].col_ref.value().name, "__komira_agg_0")
    var fare_sum = p.project[0].exprs[2].copy()
    assert_equal(fare_sum.alias_[0].child[0].when[0].cases[0].result[0].literal.value().dtype_code.value, 12)
    assert_equal(p.project[0].exprs[3].alias_[0].child[0].col_ref.value().name, "__komira_agg_2")


def test_a_select_of_aggregates_is_one_group() raises:
    var p = _plan(_one(SELECT, col("n").sum()))
    assert_equal(_names(p), "n:5? ")
    assert_equal(len(p.project[0].child[0].aggregate[0].group_by), 0)


def test_agg_refusals() raises:
    var e = _refusal(_agg(["city"], List[Expr]()))
    assert_equal(String(e), "agg needs at least one aggregate")
    var aggs = List[Expr]()
    aggs.append(col("n"))
    e = _refusal(_agg(["city"], aggs^))
    assert_equal(e.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_equal(String(e), 'agg takes aggregates; col("n") is not one: aggregate it with .sum(), .mean(), .min(), .max() or .count()')
    aggs = List[Expr]()
    aggs.append(col("city").sum())
    assert_equal(String(_refusal(_agg(["city"], aggs^))), 'col("city").sum(): sum is over Int64 and Float64 columns, not String')
    aggs = List[Expr]()
    aggs.append(col("ok").mean())
    assert_equal(String(_refusal(_agg(["city"], aggs^))), 'col("ok").mean(): mean is over Int64 and Float64 columns, not Boolean')
    aggs = List[Expr]()
    aggs.append(col("ok").max().alias("m"))
    assert_equal(String(_refusal(_agg(["city"], aggs^))), 'col("ok").max(): max is over Int64 and Float64 columns, not Boolean')
    aggs = List[Expr]()
    aggs.append(col("city").min())
    assert_equal(String(_refusal(_agg(["n"], aggs^))), 'col("city").min(): min is over Int64 and Float64 columns, not String')
    aggs = List[Expr]()
    aggs.append(col("n").sum().alias("city"))
    e = _refusal(_agg(["city"], aggs^))
    assert_equal(e.code.value(), "NAME_DUPLICATED")
    assert_equal(String(e), 'agg: the output name "city" is given twice; rename one with .alias(...)')
    aggs = List[Expr]()
    aggs.append(col("n").sum())
    e = _refusal(_agg(["nosuch"], aggs^))
    assert_equal(e.code.value(), "COLUMN_NOT_FOUND")


def _sort(var keys: List[String], descending: Bool, nulls_last: Bool) -> List[Verb]:
    var verbs = List[Verb]()
    verbs.append(verb(SORT, List[Expr](), keys^, descending, nulls_last))
    return verbs^


def test_sort_and_head() raises:
    var verbs = _sort(["city", "n"], True, False)
    verbs.append(verb(HEAD, List[Expr](), n=3))
    var p = _plan(verbs^)
    assert_equal(p._oneof0_case, 7)
    assert_equal(Int(p.limit[0].n), 3)
    assert_equal(_names(p), "city:13? fare:12? n:5? ok:1? d:15? ")
    var s = p.limit[0].child[0].sort[0].copy()
    assert_equal(len(s.keys), 2)
    assert_equal(s.keys[1], "n")
    assert_true(s.descending[0])
    assert_true(s.nulls_first[1])
    s = _plan(_sort(["n"], False, True)).sort[0].copy()
    assert_false(s.descending[0])
    assert_false(s.nulls_first[0])


def test_sort_and_head_refusals() raises:
    assert_equal(String(_refusal(_sort(List[String](), False, False))), "sort needs at least one column")
    var e = _refusal(_sort(["nosuch"], False, False))
    assert_equal(e.code.value(), "COLUMN_NOT_FOUND")
    var verbs = List[Verb]()
    verbs.append(verb(HEAD, List[Expr](), n=-1))
    e = _refusal(verbs^)
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "ARGUMENT_INVALID")
    assert_equal(String(e), "head takes a row count of 0 or more, not -1")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
