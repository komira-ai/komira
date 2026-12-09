"""komira's windows as a plan (`over`, an aggregate broadcast by a row-wise
verb, `rank`), built over a hand-made Parquet source with no library.

What it holds:
- an aggregate inside `over` is a partition-by node over the partition keys,
  unordered, its frame the whole partition, appending a column named
  `__komira_win_<i>` with the engine's field (`sum` an Int64 over an Int64
  and a Float64 over a Float64, `avg` a Float64, `count` an Int64, all never
  NULL; `min` and `max` their argument's field); a `sum` is 0 where the
  window is NULL; the verb's Project reads the window's column under the
  expression's output name; the keys may be given as a list;
- without `over`, an aggregate beside the rows of `with_columns`, `select`
  or `filter` is the window of the whole frame (no partition key), and a
  `filter` keeps the frame's columns over its windows;
- an argument that is not a column is computed into an `__komira_arg_<i>`
  column first, `len()` counting a column of 1; the same argument, and the
  same window, are one column; a gathered column takes a name no column of
  the frame and no output has;
- `rank` is `rank` ("min"), `dense_rank` ("dense"), the count less the rank
  in the other direction plus 1 ("max"), and the sum of the two halved
  ("average", a Float64), each ordered by the value (a computed one in a
  column of its own), its frame up to the row, under a CASE that is NULL
  where the value is; inside `over` it is partitioned by the keys;
- `rank("ordinal")` is `row_number` ordered by the value, NULLs last, then
  by the `order_by` of the `over` around it (with its `descending` and
  `nulls_last`), else by the frame's sort, under the same CASE;
- the output names and polars spellings of `over` and `rank`;
- a window drops a sort just under the verb and sorts again on top, by the
  keys as the outputs name them, when the outputs keep every key; the order
  of a sort is kept through a filter, a head and a projection keeping its
  keys, and lost under an aggregate or a projection that replaces a key;
- every refusal by name, with its exact message, code and stage.
"""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import col, lit
from komira import len as count_rows
from komira._build import build
from komira._plan import (
    AGG,
    FILTER,
    HEAD,
    SELECT,
    SORT,
    Verb,
    WITH_COLUMNS,
    describe,
    encode,
    field,
    output_name,
    verb,
)
from komira.expr import Expr
from komira_error import KomiraError, Stage
from plan_proto.plan import WireExpr, WireField, WireParquetSource, WirePlan, WirePlanEnvelope, WireSchema
from plan_proto.plan_vocabulary import FrameBound, FrameUnits, WindowFn
from proto_codec import decode_proto


def _fields() -> List[WireField]:
    var f = List[WireField]()
    f.append(field("id", 5, 5, False))
    f.append(field("g", 13, 0, True))
    f.append(field("h", 13, 0, True))
    f.append(field("n", 5, 5, True))
    f.append(field("fare", 12, 12, True))
    f.append(field("city", 13, 0, True))
    return f^


def _built(fields: List[WireField], var verbs: List[Verb]) raises -> WirePlan:
    var src = decode_proto[WireParquetSource](List[UInt8]())
    src.paths.append("/data/t.parquet")
    src.schema = WireSchema(fields.copy(), List[String](), List[String]())
    var env = decode_proto[WirePlanEnvelope](encode(build(src^, verbs)))
    return env.plan.value().copy()


def _plan(var verbs: List[Verb]) raises -> WirePlan:
    return _built(_fields(), verbs^)


def _one(kind: Int, var e: Expr) -> List[Verb]:
    var exprs = List[Expr]()
    exprs.append(e^)
    var verbs = List[Verb]()
    verbs.append(verb(kind, exprs^))
    return verbs^


def _two(kind: Int, var a: Expr, var b: Expr) -> List[Verb]:
    var exprs = List[Expr]()
    exprs.append(a^)
    exprs.append(b^)
    var verbs = List[Verb]()
    verbs.append(verb(kind, exprs^))
    return verbs^


def _sorted(var verbs: List[Verb], key: String, descending: Bool = False) -> List[Verb]:
    var keys = List[String]()
    keys.append(key)
    var out = List[Verb]()
    out.append(verb(SORT, List[Expr](), keys^, descending, True))
    for v in verbs:
        out.append(v.copy())
    return out^


def _names(p: WirePlan) -> String:
    var out = String("")
    for f in p.output_schema.value().fields:
        out += f.name + ":" + String(f.arrow_type_id) + ("?" if f.nullable else "") + " "
    return out


def _last(p: WirePlan) -> String:
    var f = p.output_schema.value().fields[len(p.output_schema.value().fields) - 1].copy()
    return f.name + ":" + String(f.arrow_type_id) + ("?" if f.nullable else "")


def _item(p: WirePlan, i: Int) -> WireExpr:
    """The expression under the alias of the `i`th output of the Project
    `p`."""
    return p.project[0].exprs[i].alias_[0].child[0].copy()


def test_an_aggregate_over_a_partition() raises:
    var p = _plan(_one(WITH_COLUMNS, col("n").sum().over("g").alias("t")))
    assert_equal(p._oneof0_case, 3)
    assert_equal(_names(p), "id:5 g:13? h:13? n:5? fare:12? city:13? t:5? ")
    # A sum is 0 where the window is NULL.
    var t = _item(p, 6)
    assert_equal(t._oneof0_case, 10)
    assert_equal(t.when[0].cases[0].condition[0].unary_op[0].child[0].col_ref.value().name, "__komira_win_0")
    assert_equal(t.when[0].cases[0].result[0].literal.value().int_val, 0)
    var w = p.project[0].child[0].copy()
    assert_equal(w._oneof0_case, 11)
    var node = w.partition_by[0].copy()
    assert_equal(len(node.partition_keys), 1)
    assert_equal(node.partition_keys[0], "g")
    assert_equal(len(node.order_keys), 0)
    assert_equal(len(node.nulls_first), 0)
    var e = node.partition_exprs[0].copy()
    assert_equal(e.func.value, WindowFn.PF_SUM)
    assert_equal(e.column, "n")
    assert_equal(e.alias_name, "__komira_win_0")
    assert_equal(e.frame.value().units.value, FrameUnits.FRAME_UNITS_ROWS)
    assert_equal(e.frame.value().start_tag.value, FrameBound.FRAME_BOUND_UNBOUNDED_PRECEDING)
    assert_equal(e.frame.value().end_tag.value, FrameBound.FRAME_BOUND_UNBOUNDED_FOLLOWING)
    assert_false(e.has_default)
    assert_equal(_last(w), "__komira_win_0:5")
    assert_equal(node.child[0]._oneof0_case, 1)


def _window(e: Expr) raises -> WirePlan:
    """The plan of with_columns(e) under its Project: the last window."""
    var p = _plan(_one(WITH_COLUMNS, e.copy()))
    return p.project[0].child[0].copy()


def test_each_aggregate_is_its_window() raises:
    var sum = _window(col("fare").sum().over(["g", "h"]))
    assert_equal(len(sum.partition_by[0].partition_keys), 2)
    assert_equal(sum.partition_by[0].partition_keys[1], "h")
    assert_equal(_last(sum), "__komira_win_0:12")
    var mean = _window(col("n").mean().over("g"))
    assert_equal(mean.partition_by[0].partition_exprs[0].func.value, WindowFn.PF_AVG)
    assert_equal(_last(mean), "__komira_win_0:12")
    var low = _window(col("n").min().over("g"))
    assert_equal(low.partition_by[0].partition_exprs[0].func.value, WindowFn.PF_MIN)
    assert_equal(_last(low), "__komira_win_0:5?")
    var high = _window(col("id").max().over("g"))
    assert_equal(high.partition_by[0].partition_exprs[0].func.value, WindowFn.PF_MAX)
    assert_equal(_last(high), "__komira_win_0:5")
    var count = _window(col("city").count().over("g"))
    assert_equal(count.partition_by[0].partition_exprs[0].func.value, WindowFn.PF_COUNT)
    assert_equal(count.partition_by[0].partition_exprs[0].column, "city")
    assert_equal(_last(count), "__komira_win_0:5")
    # A Float64 sum is 0.0 where the window is NULL.
    var p = _plan(_one(WITH_COLUMNS, col("fare").sum().over("g")))
    assert_equal(_names(p), "id:5 g:13? h:13? n:5? fare:12? city:13? ")
    assert_equal(_item(p, 4).when[0].cases[0].result[0].literal.value().float_val, 0.0)


def test_an_argument_is_a_column_of_its_own() raises:
    var p = _plan(
        _two(WITH_COLUMNS, (col("n") + 1).sum().over("g").alias("a"), (col("n") + 1).max().over("g").alias("b"))
    )
    var second = p.project[0].child[0].copy()
    var first = second.partition_by[0].child[0].copy()
    var pre = first.partition_by[0].child[0].copy()
    assert_equal(pre._oneof0_case, 3)
    assert_equal(_names(pre), "id:5 g:13? h:13? n:5? fare:12? city:13? __komira_arg_0:5? ")
    assert_equal(pre.project[0].exprs[6].alias_[0].name, "__komira_arg_0")
    assert_equal(first.partition_by[0].partition_exprs[0].column, "__komira_arg_0")
    assert_equal(second.partition_by[0].partition_exprs[0].column, "__komira_arg_0")
    assert_equal(second.partition_by[0].partition_exprs[0].alias_name, "__komira_win_2")
    # The same window twice is one column.
    var same = _plan(_two(WITH_COLUMNS, col("n").sum().over("g").alias("a"), col("n").sum().over("g").alias("b")))
    assert_equal(same.project[0].child[0].partition_by[0].child[0]._oneof0_case, 1)
    # len() counts a column of 1.
    var rows = _window(count_rows().over("g"))
    assert_equal(rows.partition_by[0].partition_exprs[0].column, "__komira_arg_0")
    assert_equal(rows.partition_by[0].child[0].project[0].exprs[6].alias_[0].child[0].literal.value().int_val, 1)


def test_gathered_names_avoid_the_frame_and_the_outputs() raises:
    var fields = _fields()
    fields.append(field("__komira_arg_0", 5, 5, True))
    var p = _built(fields, _one(WITH_COLUMNS, (col("n") * 2).sum().alias("__komira_win_1")))
    var w = p.project[0].child[0].copy()
    assert_equal(w.partition_by[0].partition_exprs[0].column, "___komira_arg_0")
    assert_equal(w.partition_by[0].partition_exprs[0].alias_name, "___komira_win_1")


def test_a_broadcast() raises:
    # with_columns: in place of n, over the whole frame.
    var p = _plan(_one(WITH_COLUMNS, col("n").sum()))
    assert_equal(_names(p), "id:5 g:13? h:13? n:5? fare:12? city:13? ")
    assert_equal(len(p.project[0].child[0].partition_by[0].partition_keys), 0)
    # select: an aggregate beside a column, and a window.
    var s = _plan(_two(SELECT, col("city"), col("n").mean().alias("m")))
    assert_equal(_names(s), "city:13? m:12 ")
    assert_equal(s.project[0].child[0]._oneof0_case, 11)
    s = _plan(_two(SELECT, count_rows(), col("n").rank()))
    assert_equal(_names(s), "len:5 n:12? ")
    # filter: the frame's columns, over the rows where the predicate is true.
    var f = _plan(_one(FILTER, col("n") > col("n").mean()))
    assert_equal(f._oneof0_case, 3)
    assert_equal(_names(f), "id:5 g:13? h:13? n:5? fare:12? city:13? ")
    var kept = f.project[0].child[0].copy()
    assert_equal(kept._oneof0_case, 2)
    assert_equal(kept.filter[0].predicate[0].binary_op[0].right[0].col_ref.value().name, "__komira_win_0")
    assert_equal(kept.filter[0].child[0]._oneof0_case, 11)
    # A column under over is the column.
    var c = _plan(_one(WITH_COLUMNS, col("n").over("g").alias("m")))
    assert_equal(c.project[0].exprs[6].alias_[0].child[0].col_ref.value().name, "n")
    assert_equal(c.project[0].child[0]._oneof0_case, 1)


def _ranked(p: WirePlan) -> List[WirePlan]:
    """The partition-by nodes under the Project `p`, the last first."""
    var out = List[WirePlan]()
    var at = p.project[0].child[0].copy()
    while at._oneof0_case == 11:
        out.append(at.copy())
        var below = at.partition_by[0].child[0].copy()
        at = below^
    return out^


def test_rank() raises:
    var p = _plan(_one(WITH_COLUMNS, col("n").rank("min").alias("r")))
    var nodes = _ranked(p)
    assert_equal(len(nodes), 1)
    var node = nodes[0].partition_by[0].copy()
    assert_equal(node.partition_exprs[0].func.value, WindowFn.PF_RANK)
    assert_equal(node.partition_exprs[0].column, "")
    assert_equal(node.order_keys[0], "n")
    assert_false(node.descending[0])
    assert_equal(node.partition_exprs[0].frame.value().units.value, FrameUnits.FRAME_UNITS_RANGE)
    assert_equal(node.partition_exprs[0].frame.value().end_tag.value, FrameBound.FRAME_BOUND_CURRENT_ROW)
    assert_equal(_names(p), "id:5 g:13? h:13? n:5? fare:12? city:13? r:5? ")
    # NULL where the value is NULL.
    var masked = _item(p, 6).when[0].copy()
    assert_equal(masked.cases[0].condition[0].unary_op[0].child[0].col_ref.value().name, "n")
    assert_equal(masked.cases[0].result[0].literal.value().null_dtype_code.value, 5)
    var dense = _ranked(_plan(_one(WITH_COLUMNS, col("n").rank("dense", descending=True).over("g"))))
    assert_equal(dense[0].partition_by[0].partition_exprs[0].func.value, WindowFn.PF_DENSE_RANK)
    assert_true(dense[0].partition_by[0].descending[0])
    assert_equal(dense[0].partition_by[0].partition_keys[0], "g")
    # "max": the count less the rank in the other direction, plus 1.
    var top = _ranked(_plan(_one(WITH_COLUMNS, col("n").rank("max"))))
    assert_equal(len(top), 2)
    assert_equal(top[1].partition_by[0].partition_exprs[0].func.value, WindowFn.PF_COUNT)
    assert_equal(top[1].partition_by[0].partition_exprs[0].column, "n")
    assert_true(top[0].partition_by[0].descending[0])
    # "average": the "min" and "max" ranks, halved, a Float64.
    var mean = _plan(_one(WITH_COLUMNS, col("n").rank(descending=True)))
    var avg = _ranked(mean)
    assert_equal(len(avg), 3)
    assert_false(avg[1].partition_by[0].descending[0])
    assert_true(avg[0].partition_by[0].descending[0])
    assert_equal(_names(mean), "id:5 g:13? h:13? n:12? fare:12? city:13? ")
    assert_equal(_item(mean, 3).when[0].cases[0].result[0].literal.value().null_dtype_code.value, 12)
    # A computed value is ranked as a column of its own.
    var cast = _ranked(_plan(_one(WITH_COLUMNS, col("fare").cast("int64").rank("min").alias("r"))))
    assert_equal(cast[0].partition_by[0].order_keys[0], "__komira_arg_0")


def test_rank_ordinal_breaks_ties_in_the_order_rows_are_read() raises:
    # The frame's sort, descending with NULLs last, after the value.
    var p = _plan(_sorted(_one(WITH_COLUMNS, col("n").rank("ordinal", descending=True).alias("r")), "id", True))
    var below = p.sort[0].child[0].copy()
    var nodes = _ranked(below)
    assert_equal(len(nodes), 1)
    var node = nodes[0].partition_by[0].copy()
    assert_equal(node.partition_exprs[0].func.value, WindowFn.PF_ROW_NUMBER)
    assert_equal(node.partition_exprs[0].column, "")
    assert_equal(len(node.partition_keys), 0)
    assert_equal(len(node.order_keys), 2)
    assert_equal(node.order_keys[0], "n")
    assert_true(node.descending[0])
    assert_false(node.nulls_first[0])
    assert_equal(node.order_keys[1], "id")
    assert_true(node.descending[1])
    assert_false(node.nulls_first[1])
    assert_equal(_names(p), "id:5 g:13? h:13? n:5? fare:12? city:13? r:5? ")
    # NULL where the value is NULL.
    var masked = _item(below, 6).when[0].copy()
    assert_equal(masked.cases[0].condition[0].unary_op[0].child[0].col_ref.value().name, "n")
    assert_equal(masked.cases[0].result[0].literal.value().null_dtype_code.value, 5)
    # Inside `over`, its `order_by` with its flags on every key, on a frame
    # with no sort.
    var q = _plan(
        _one(
            WITH_COLUMNS,
            col("n").rank("ordinal").over("g", order_by=["h", "id"], descending=True, nulls_last=True),
        )
    )
    var over = _ranked(q)[0].partition_by[0].copy()
    assert_equal(over.partition_keys[0], "g")
    assert_equal(len(over.order_keys), 3)
    assert_equal(over.order_keys[1], "h")
    assert_equal(over.order_keys[2], "id")
    assert_false(over.descending[0])
    assert_true(over.descending[1])
    assert_true(over.descending[2])
    assert_false(over.nulls_first[1])
    assert_false(over.nulls_first[2])
    # The `order_by` of `over` stands in for the frame's sort; NULLs first
    # unless `nulls_last`.
    var r = _plan(_sorted(_one(WITH_COLUMNS, col("n").rank("ordinal").over("g", order_by=["h"])), "id"))
    var by_h = _ranked(r.sort[0].child[0])[0].partition_by[0].copy()
    assert_equal(len(by_h.order_keys), 2)
    assert_equal(by_h.order_keys[1], "h")
    assert_false(by_h.descending[1])
    assert_true(by_h.nulls_first[1])
    # `over` without `order_by`: the frame's sort, its NULLs where the sort
    # puts them (last: `_sorted` sorts with nulls_last).
    var s = _plan(_sorted(_one(WITH_COLUMNS, col("n").rank("ordinal").over("g")), "id"))
    var by_id = _ranked(s.sort[0].child[0])[0].partition_by[0].copy()
    assert_equal(by_id.partition_keys[0], "g")
    assert_equal(by_id.order_keys[1], "id")
    assert_false(by_id.nulls_first[1])
    # The other methods keep the engine's default NULL placement.
    var plain = _ranked(_plan(_one(WITH_COLUMNS, col("n").rank("min"))))[0].partition_by[0].copy()
    assert_equal(len(plain.nulls_first), 0)


def test_names_and_spelling() raises:
    assert_equal(output_name(col("n").sum().over("g")), "n")
    assert_equal(output_name(col("n").rank()), "n")
    assert_equal(describe(col("n").sum().over("g", "h")), 'col("n").sum().over("g", "h")')
    assert_equal(describe(col("n").sum().over("g", order_by=["id", "n"])), 'col("n").sum().over("g", order_by=["id", "n"])')
    assert_equal(describe(col("n").sum().over(order_by=["id"])), 'col("n").sum().over(order_by=["id"])')
    assert_equal(describe(col("n").rank()), "col(\"n\").rank('average')")
    assert_equal(describe(col("n").rank("dense", descending=True)), "col(\"n\").rank('dense', descending=True)")
    # A refusal over a window's value spells the window.
    var e = _refusal(_one(WITH_COLUMNS, col("n").sum().over("g") + col("city")))
    assert_equal(String(e), '(col("n").sum().over("g") + col("city")): + joins two String expressions, not Int64 and String')


def _keys(p: WirePlan) -> String:
    var out = String("")
    for i in range(len(p.sort[0].keys)):
        out += p.sort[0].keys[i] + ("-" if p.sort[0].descending[i] else "+") + ("n" if p.sort[0].nulls_first[i] else "") + " "
    return out


def test_a_sorted_frame_is_sorted_again() raises:
    # The sort under the verb is dropped and applied on top.
    var p = _plan(_sorted(_one(WITH_COLUMNS, col("n").sum().over("g").alias("t")), "id", True))
    assert_equal(p._oneof0_case, 6)
    assert_equal(_keys(p), "id- ")
    assert_equal(p.sort[0].child[0].project[0].child[0].partition_by[0].child[0]._oneof0_case, 1)
    # Through a filter and a head: kept, and sorted on top.
    var verbs = _sorted(_one(FILTER, col("n") > 1), "id")
    verbs.append(verb(HEAD, List[Expr](), n=3))
    verbs.append(verb(WITH_COLUMNS, _one(WITH_COLUMNS, count_rows().over("g"))[0].exprs.copy()))
    p = _plan(verbs^)
    assert_equal(_keys(p), "id+ ")
    assert_equal(p.sort[0].child[0].project[0].child[0].partition_by[0].child[0].project[0].child[0]._oneof0_case, 7)
    # Through a select that keeps the key under another name.
    verbs = _sorted(_two(SELECT, col("id").alias("k"), col("n")), "id")
    verbs.append(verb(WITH_COLUMNS, _one(WITH_COLUMNS, col("n").max().over("k").alias("m"))[0].exprs.copy()))
    p = _plan(verbs^)
    assert_equal(_keys(p), "k+ ")
    # A select of the window keeps the key as it is.
    p = _plan(_sorted(_two(SELECT, col("id"), col("n").rank()), "id"))
    assert_equal(_keys(p), "id+ ")
    # A filter keeps the frame's columns, so its key.
    p = _plan(_sorted(_one(FILTER, col("n") == col("n").max()), "id"))
    assert_equal(_keys(p), "id+ ")


def test_an_unordered_frame_is_not_sorted() raises:
    assert_equal(_plan(_one(WITH_COLUMNS, col("n").sum().over("g")))._oneof0_case, 3)
    # A window that replaces the sort key.
    var p = _plan(_sorted(_one(WITH_COLUMNS, col("id").rank()), "id"))
    assert_equal(p._oneof0_case, 3)
    # A select that drops it.
    p = _plan(_sorted(_two(SELECT, col("n"), col("n").sum().alias("t")), "id"))
    assert_equal(p._oneof0_case, 3)
    # A projection under the window that replaces it.
    var verbs = _sorted(_one(WITH_COLUMNS, lit(1).alias("id")), "id")
    verbs.append(verb(WITH_COLUMNS, _one(WITH_COLUMNS, col("n").sum().over("g"))[0].exprs.copy()))
    assert_equal(_plan(verbs^)._oneof0_case, 3)
    # A projection of a frame with no sort.
    verbs = _two(SELECT, col("n"), col("g"))
    verbs.append(verb(WITH_COLUMNS, _one(WITH_COLUMNS, col("n").sum().over("g"))[0].exprs.copy()))
    assert_equal(_plan(verbs^)._oneof0_case, 3)
    # An aggregate's groups have no order.
    var keys = List[String]()
    keys.append("g")
    var aggs = List[Expr]()
    aggs.append(col("n").sum())
    verbs = _sorted(List[Verb](), "g")
    verbs.append(verb(AGG, aggs^, keys^))
    verbs.append(verb(WITH_COLUMNS, _one(WITH_COLUMNS, col("n").rank())[0].exprs.copy()))
    assert_equal(_plan(verbs^)._oneof0_case, 3)


def _refusal(var verbs: List[Verb]) raises -> KomiraError:
    var src = decode_proto[WireParquetSource](List[UInt8]())
    src.schema = WireSchema(_fields(), List[String](), List[String]())
    try:
        _ = build(src^, verbs)
    except err:
        return err^
    return KomiraError(Stage.RUNTIME, "built")


def _refused(var verbs: List[Verb], code: String, message: String) raises:
    var e = _refusal(verbs^)
    assert_equal(e.code.value(), code)
    assert_equal(String(e), message)
    assert_true(e.stage == (Stage.SETUP if code == "ARGUMENT_INVALID" else Stage.BIND))


comptime _U = "EXPRESSION_UNSUPPORTED"


def test_over_refusals() raises:
    _refused(_one(WITH_COLUMNS, col("n").sum().over()), "ARGUMENT_INVALID", "over needs a partition key or an order_by")
    _refused(
        _one(WITH_COLUMNS, col("n").sum().over("g", mapping_strategy="explode")),
        _U,
        "over: mapping_strategy='explode' changes the number of rows or gives a list; only mapping_strategy='group_to_rows' is supported",
    )
    _refused(_one(WITH_COLUMNS, col("n").sum().over("g", "g")), "ARGUMENT_INVALID", "over: a partition key is named more than once")
    _refused(_one(WITH_COLUMNS, col("n").sum().over("nosuch")), "COLUMN_NOT_FOUND", 'column "nosuch" not found; the columns are: id, g, h, n, fare, city')
    _refused(_one(WITH_COLUMNS, col("n").sum().over("g", order_by=["nosuch"])), "COLUMN_NOT_FOUND", 'column "nosuch" not found; the columns are: id, g, h, n, fare, city')
    _refused(_one(SELECT, col("n").sum().over("g").over("h")), _U, "select: over() inside over() is not supported")
    _refused(_one(FILTER, col("nosuch") > col("n").mean()), "COLUMN_NOT_FOUND", 'column "nosuch" not found; the columns are: id, g, h, n, fare, city')


def test_rank_refusals() raises:
    _refused(
        _one(WITH_COLUMNS, col("n").rank("first")),
        "ARGUMENT_INVALID",
        "rank: method must be one of 'average', 'min', 'max', 'dense', 'ordinal', 'random', not 'first'",
    )
    _refused(
        _one(WITH_COLUMNS, col("n").rank("random")),
        _U,
        "rank: method='random' breaks ties at random, and a plan has no row order; use method='min', 'max', 'dense' or 'average'",
    )
    _refused(_one(WITH_COLUMNS, col("n").rank(seed=1)), _U, "rank: seed= is for method='random', which is not supported")
    # "ordinal" on a frame with no sort and no `order_by` around it; an
    # `order_by` of another `over` of the verb is not its order.
    _refused(
        _one(WITH_COLUMNS, col("n").rank("ordinal")),
        _U,
        "with_columns: rank(method='ordinal') reads the rows in order, and a plan promises no row order unless it is sorted; sort(...) the frame first, or give the order with .over(..., order_by=...)",
    )
    _refused(
        _two(SELECT, col("n").sum().over("g", order_by=["id"]), col("n").rank("ordinal").over("g").alias("r")),
        _U,
        "select: rank(method='ordinal') reads the rows in order, and a plan promises no row order unless it is sorted; sort(...) the frame first, or give the order with .over(..., order_by=...)",
    )
    _refused(
        _one(WITH_COLUMNS, (col("n").sum() + 1).rank()),
        _U,
        "rank: 'n' is already an aggregate; an aggregate of an aggregate is not supported",
    )
    _refused(
        _one(WITH_COLUMNS, col("n").rank().rank()),
        _U,
        "with_columns: a window over the result of another window is not supported; compute the inner one with with_columns(...) first",
    )
    # The rank of a window over a partition is not an aggregate of one.
    _refused(
        _one(FILTER, col("n").sum().over("g").rank() > 1),
        _U,
        "filter: a window over the result of another window is not supported; compute the inner one with with_columns(...) first",
    )


def test_windows_where_none_is_computed() raises:
    _refused(
        _one(WITH_COLUMNS, col("n").sum().over("g").sum()),
        _U,
        "with_columns: over() is a window inside an aggregate or a sort key, which is not supported",
    )
    _refused(
        _one(SELECT, col("n").rank("min").max()),
        _U,
        "select: rank(method='min') is a window inside an aggregate or a sort key, which is not supported",
    )
    # A window's own refusal comes first.
    _refused(_one(SELECT, col("n").rank("x").max()), "ARGUMENT_INVALID", "rank: method must be one of 'average', 'min', 'max', 'dense', 'ordinal', 'random', not 'x'")
    _refused(_one(SELECT, col("n").sum().over().max()), "ARGUMENT_INVALID", "over needs a partition key or an order_by")
    var keys = List[String]()
    keys.append("g")
    var aggs = List[Expr]()
    aggs.append(col("n").sum().over("h").alias("t"))
    var verbs = List[Verb]()
    verbs.append(verb(AGG, aggs^, keys.copy()))
    _refused(
        verbs^,
        _U,
        "agg: over() is a window, which is not supported inside group_by().agg(); compute it with with_columns(...) first",
    )
    aggs = List[Expr]()
    aggs.append(col("n").rank().max())
    verbs = List[Verb]()
    verbs.append(verb(AGG, aggs^, keys.copy()))
    _refused(verbs^, _U, "agg: rank(method='average') is a window inside an aggregate or a sort key, which is not supported")
    aggs = List[Expr]()
    aggs.append(col("n").rank("dense"))
    verbs = List[Verb]()
    verbs.append(verb(AGG, aggs^, keys.copy()))
    _refused(
        verbs^,
        _U,
        "agg: rank(method='dense') is a window, which is not supported inside group_by().agg(); compute it with with_columns(...) first",
    )


def test_aggregate_refusals() raises:
    _refused(
        _one(WITH_COLUMNS, col("city").sum().over("g")),
        _U,
        'col("city").sum(): sum is over Int64 and Float64 columns, not String',
    )
    # A select of aggregates only, one of them computed over: one row, which
    # this package does not build yet.
    _refused(
        _one(SELECT, col("n").sum() + 1),
        _U,
        'col("n").sum() is an aggregate; aggregates go in group_by(...).agg(...), or in a select of aggregates only',
    )
    _refused(
        _two(SELECT, lit(2) * col("n").sum(), count_rows()),
        _U,
        "select mixes aggregates with other expressions; put the aggregates in group_by(...).agg(...)",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
