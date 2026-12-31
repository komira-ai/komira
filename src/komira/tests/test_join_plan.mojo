"""komira's joins and concat as a plan, built over hand-made Parquet sources
with no library.

The left input is `id`, `name`, `v` and the right `id`, `v`, `w`, each column
not nullable, so that a side an outer join pads is seen to become nullable.

What it holds:
- each `how` is a WireJoinNode of its JoinType with the engine's own
  algorithm choice and no residual, under polars' output columns:
  - inner: the right input renamed first (its key to `__komira_key_id`, its
    `v` to `v_right`), joined on `id` and `__komira_key_id`, under a Project
    that drops the right key; left pads the right side (nullable);
  - full: both keys, the right one `id_right`, and every side nullable, with
    no Project over the join, whose columns are polars' already; with
    `coalesce=True` the key is a CASE of the left key, or the right one where
    it is NULL;
  - right: the left columns but the key, then the right ones, the right key
    renamed to `__komira_right_id` in the join; the left side nullable;
  - semi and anti: the left columns, over the right input as it is, with no
    Project; cross: no keys, the right `id` named `id_right`, and over two
    inputs of other names nothing renamed and no Project;
- `left_on` and `right_on` of other names; a fresh name that a column has is
  prefixed with `_`; a right column renamed out of the way of a right column
  named like its suffixed name; `suffix`;
- `join_where`: a Filter of its predicates over the cross join;
- `concat`: a Union of its inputs with the first input's fields, the concat
  of one input that input;
- every refusal by name, with its exact message, code and stage, in the
  order komira's Python frames raise them: an unknown `how`,
  `nulls_equal=True`, a `validate` other than "m:m", a `maintain_order`
  other than None or "none", an empty `suffix`, keys of a cross join, keys
  given twice over or not at all, no key, a key named twice or not there on
  either side, `left_on` and `right_on` of two lengths, keys of two types
  (polars' names: Int64, String, Date), how="right" with a column of one
  name on both sides or with `coalesce=False`, a right column whose
  suffixed name the output already has; `join_where` with no predicate,
  with an aggregate, with a predicate that is not a Boolean, and its empty
  suffix; concat's `how`, no frames, other names or order, other types, and
  inputs of one polars type but another Arrow type or nullability.
"""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import col, lit
from komira._build import build
from komira._join import JoinOptions, join, union_all, where_options
from komira._plan import Node, Verb, field
from komira.expr import Expr
from komira_error import KomiraError, Stage
from plan_proto.plan import WireField, WireParquetSource, WirePlan, WireSchema
from plan_proto.plan_vocabulary import JoinAlgo, JoinType
from proto_codec import decode_proto


def _fields(*spec: String) raises -> List[WireField]:
    """Not-nullable fields, each `name:arrow`."""
    var out = List[WireField]()
    for s in spec:
        var parts = s.split(":")
        var arrow = UInt32(atol(parts[1]))
        out.append(field(String(parts[0]), arrow, Int(arrow) if arrow <= 12 else 0, False))
    return out^


def _node(var fields: List[WireField]) raises -> Node:
    var src = decode_proto[WireParquetSource](List[UInt8]())
    src.paths.append("/data/t.parquet")
    src.schema = WireSchema(fields^, List[String](), List[String]())
    return build(src^, List[Verb]())


def _left() raises -> Node:
    return _node(_fields("id:5", "name:13", "v:5"))


def _right() raises -> Node:
    return _node(_fields("id:5", "v:5", "w:13"))


def _keys(*names: String) -> Optional[List[String]]:
    var out = List[String]()
    for n in names:
        out.append(n)
    return Optional(out^)


def _opts(
    how: String = "inner",
    on: Optional[List[String]] = None,
    left_on: Optional[List[String]] = None,
    right_on: Optional[List[String]] = None,
    suffix: String = "_right",
    validate: String = "m:m",
    nulls_equal: Bool = False,
    coalesce: Optional[Bool] = None,
    maintain_order: Optional[String] = None,
) -> JoinOptions:
    return JoinOptions(
        "join", how, on.copy(), left_on.copy(), right_on.copy(), suffix, validate, nulls_equal, coalesce,
        maintain_order, List[Expr](),
    )


def _on_id(how: String) -> JoinOptions:
    return _opts(how, on=_keys("id"))


def _names(p: WirePlan) -> String:
    var out = String("")
    for f in p.output_schema.value().fields:
        out += f.name + ":" + String(f.arrow_type_id) + ("?" if f.nullable else "") + " "
    return out


def _joined(var left: Node, var right: Node, o: JoinOptions) raises -> WirePlan:
    return join(left^, right^, o).plan.copy()


def _refusal(var left: Node, var right: Node, o: JoinOptions) -> KomiraError:
    try:
        _ = join(left^, right^, o)
    except err:
        return err^
    return KomiraError(Stage.RUNTIME, "joined")


def _union_refusal(var inputs: List[Node], how: String = "vertical") -> KomiraError:
    try:
        _ = union_all(inputs^, how)
    except err:
        return err^
    return KomiraError(Stage.RUNTIME, "concatenated")


def _check(e: KomiraError, code: String, message: String) raises:
    assert_equal(e.code.value(), code)
    assert_equal(String(e), message)
    assert_true(e.stage == (Stage.SETUP if code == "ARGUMENT_INVALID" else Stage.BIND))


def _one(var a: Node) -> List[Node]:
    var out = List[Node]()
    out.append(a^)
    return out^


def _two(var a: Node, var b: Node) -> List[Node]:
    var out = List[Node]()
    out.append(a^)
    out.append(b^)
    return out^


def _project_names(p: WirePlan) -> String:
    """The column each item of the Project `p` reads, `<col>` or `<col> as
    <name>`."""
    var out = String("")
    for e in p.project[0].exprs:
        if e._oneof0_case == 1:
            out += e.col_ref.value().name + " "
        else:
            out += e.alias_[0].child[0].col_ref.value().name + " as " + e.alias_[0].name + " "
    return out


# --- the joins -----------------------------------------------------------------


def test_inner_join_renames_the_right_input_and_drops_its_key() raises:
    var p = _joined(_left(), _right(), _on_id("inner"))
    assert_equal(p._oneof0_case, 3)
    assert_equal(_names(p), "id:5 name:13 v:5 v_right:5 w:13 ")
    var j = p.project[0].child[0].copy()
    assert_equal(j._oneof0_case, 5)
    assert_equal(_names(j), "id:5 name:13 v:5 __komira_key_id:5 v_right:5 w:13 ")
    ref node = j.join[0]
    assert_equal(node.join_type.value, JoinType.JOIN_INNER)
    assert_equal(node.algo_hint.value, JoinAlgo.JOIN_ALGO_AUTO)
    assert_false(node.has_residual)
    assert_equal(len(node.residual), 0)
    assert_equal(node.left_on[0], "id")
    assert_equal(node.right_on[0], "__komira_key_id")
    assert_equal(node.left[0]._oneof0_case, 1)
    assert_equal(_project_names(node.right[0]), "id as __komira_key_id v as v_right w ")
    assert_equal(_project_names(p), "id name v v_right w ")


def test_left_join_pads_the_right_side() raises:
    var p = _joined(_left(), _right(), _on_id("left"))
    assert_equal(_names(p), "id:5 name:13 v:5 v_right:5? w:13? ")
    assert_equal(p.project[0].child[0].join[0].join_type.value, JoinType.JOIN_LEFT)


def test_full_join_keeps_both_keys_with_no_project() raises:
    var p = _joined(_left(), _right(), _on_id("full"))
    assert_equal(p._oneof0_case, 5)
    assert_equal(_names(p), "id:5? name:13? v:5? id_right:5? v_right:5? w:13? ")
    assert_equal(p.join[0].join_type.value, JoinType.JOIN_FULL)
    assert_equal(p.join[0].right_on[0], "id_right")
    assert_equal(_project_names(p.join[0].right[0]), "id as id_right v as v_right w ")


def test_full_join_with_coalesce_merges_the_key() raises:
    var p = _joined(_left(), _right(), _opts("full", on=_keys("id"), coalesce=True))
    assert_equal(_names(p), "id:5? name:13? v:5? v_right:5? w:13? ")
    var key = p.project[0].exprs[0].copy()
    assert_equal(key._oneof0_case, 6)
    assert_equal(key.alias_[0].name, "id")
    ref branch = key.alias_[0].child[0]
    assert_equal(branch._oneof0_case, 10)
    ref when = branch.when[0]
    assert_equal(when.cases[0].condition[0].unary_op[0].child[0].col_ref.value().name, "id")
    assert_equal(when.cases[0].result[0].col_ref.value().name, "__komira_key_id")
    assert_equal(when.default_expr[0].col_ref.value().name, "id")
    assert_equal(p.project[0].child[0].join[0].right_on[0], "__komira_key_id")


def test_right_join_gives_the_left_columns_but_the_key_then_the_right() raises:
    var right = _node(_fields("id:5", "w:13"))
    var p = _joined(_left(), right^, _on_id("right"))
    assert_equal(_names(p), "name:13? v:5? id:5 w:13 ")
    assert_equal(_project_names(p), "name v __komira_right_id as id w ")
    ref node = p.project[0].child[0].join[0]
    assert_equal(node.join_type.value, JoinType.JOIN_RIGHT)
    assert_equal(node.right_on[0], "__komira_right_id")
    # coalesce=True is how="right"'s own layout.
    var merged = _joined(_left(), _node(_fields("id:5", "w:13")), _opts("right", on=_keys("id"), coalesce=True))
    assert_equal(_names(merged), "name:13? v:5? id:5 w:13 ")


def test_semi_and_anti_joins_give_the_left_columns_with_no_project() raises:
    var semi = _joined(_left(), _right(), _on_id("semi"))
    assert_equal(semi._oneof0_case, 5)
    assert_equal(_names(semi), "id:5 name:13 v:5 ")
    assert_equal(semi.join[0].join_type.value, JoinType.JOIN_SEMI)
    assert_equal(semi.join[0].right[0]._oneof0_case, 1)
    assert_equal(semi.join[0].right_on[0], "id")
    var anti = _joined(_left(), _right(), _on_id("anti"))
    assert_equal(anti.join[0].join_type.value, JoinType.JOIN_ANTI)
    assert_equal(_names(anti), "id:5 name:13 v:5 ")


def test_cross_join_takes_no_keys() raises:
    var p = _joined(_left(), _right(), _opts("cross"))
    assert_equal(_names(p), "id:5 name:13 v:5 id_right:5 v_right:5 w:13 ")
    assert_equal(p.join[0].join_type.value, JoinType.JOIN_CROSS)
    assert_equal(len(p.join[0].left_on), 0)
    assert_equal(len(p.join[0].right_on), 0)
    # Two inputs of other names: nothing renamed, no Project.
    var plain = _joined(_node(_fields("a:5")), _node(_fields("b:13")), _opts("cross"))
    assert_equal(plain._oneof0_case, 5)
    assert_equal(plain.join[0].right[0]._oneof0_case, 1)
    assert_equal(_names(plain), "a:5 b:13 ")


def test_left_on_and_right_on_of_other_names() raises:
    var right = _node(_fields("rid:5", "w:13"))
    var p = _joined(_left(), right^, _opts(left_on=_keys("id"), right_on=_keys("rid")))
    assert_equal(_names(p), "id:5 name:13 v:5 w:13 ")
    assert_equal(p.project[0].child[0].join[0].right_on[0], "__komira_key_rid")


def test_a_fresh_name_a_column_has_is_prefixed() raises:
    var left = _node(_fields("id:5", "__komira_key_id:5"))
    var p = _joined(left^, _node(_fields("id:5", "w:13")), _on_id("inner"))
    assert_equal(p.project[0].child[0].join[0].right_on[0], "___komira_key_id")
    assert_equal(_names(p), "id:5 __komira_key_id:5 w:13 ")


def test_a_right_column_is_renamed_out_of_the_way_of_its_suffixed_name() raises:
    # The right `v` is named `v_right` in the output, a name the right key
    # has in the right input: the join names the right `v` apart.
    var left = _node(_fields("k:5", "v:5"))
    var right = _node(_fields("v:5", "v_right:5"))
    var p = _joined(left^, right^, _opts(left_on=_keys("k"), right_on=_keys("v_right")))
    assert_equal(_names(p), "k:5 v:5 v_right:5 ")
    assert_equal(_project_names(p), "k v __komira_right_v as v_right ")
    ref node = p.project[0].child[0].join[0]
    assert_equal(node.right_on[0], "__komira_key_v_right")
    assert_equal(_project_names(node.right[0]), "v as __komira_right_v v_right as __komira_key_v_right ")


def test_suffix_names_the_right_columns() raises:
    var p = _joined(_left(), _right(), _opts(on=_keys("id"), suffix="_r"))
    assert_equal(_names(p), "id:5 name:13 v:5 v_r:5 w:13 ")


def test_coalesce_false_keeps_the_right_key() raises:
    var p = _joined(_left(), _right(), _opts(on=_keys("id"), coalesce=False))
    assert_equal(_names(p), "id:5 name:13 v:5 id_right:5 v_right:5 w:13 ")
    assert_equal(p._oneof0_case, 5)


def test_maintain_order_none_is_taken() raises:
    var p = _joined(_left(), _right(), _opts(on=_keys("id"), maintain_order=String("none")))
    assert_equal(_names(p), "id:5 name:13 v:5 v_right:5 w:13 ")


def test_join_where_filters_the_cross_join() raises:
    var preds = List[Expr]()
    preds.append(col("v") < col("v_right"))
    var p = _joined(_left(), _right(), where_options(preds^, "_right"))
    assert_equal(p._oneof0_case, 2)
    assert_equal(_names(p), "id:5 name:13 v:5 id_right:5 v_right:5 w:13 ")
    ref cross = p.filter[0].child[0].join[0]
    assert_equal(cross.join_type.value, JoinType.JOIN_CROSS)
    ref pred = p.filter[0].predicate[0].binary_op[0]
    assert_equal(pred.left[0].col_ref.value().name, "v")
    assert_equal(pred.right[0].col_ref.value().name, "v_right")


# --- the join's refusals ---------------------------------------------------------


def test_join_refuses_its_keywords() raises:
    _check(
        _refusal(_left(), _right(), _on_id("outer")),
        "ARGUMENT_INVALID",
        "join: how must be one of 'inner', 'left', 'right', 'full', 'semi', 'anti', 'cross', not 'outer'",
    )
    _check(
        _refusal(_left(), _right(), _opts(on=_keys("id"), nulls_equal=True)),
        "EXPRESSION_UNSUPPORTED",
        "join: nulls_equal=True is not supported: in a plan a null key matches nothing",
    )
    _check(
        _refusal(_left(), _right(), _opts(on=_keys("id"), validate="1:1")),
        "EXPRESSION_UNSUPPORTED",
        "join: validate='1:1' checks that keys are unique, which is not supported; only validate='m:m' is",
    )
    _check(
        _refusal(_left(), _right(), _opts(on=_keys("id"), maintain_order=String("left"))),
        "EXPRESSION_UNSUPPORTED",
        "join: maintain_order='left' keeps an input's row order, and a join promises none; sort the result",
    )
    _check(
        _refusal(_left(), _right(), _opts(on=_keys("id"), suffix="")),
        "ARGUMENT_INVALID",
        "join: suffix must be a non-empty str",
    )


def test_join_refuses_keys_given_wrongly() raises:
    comptime cross = "join: a cross join takes no keys"
    _check(_refusal(_left(), _right(), _opts("cross", on=_keys("id"))), "ARGUMENT_INVALID", cross)
    _check(_refusal(_left(), _right(), _opts("cross", left_on=_keys("id"))), "ARGUMENT_INVALID", cross)
    _check(_refusal(_left(), _right(), _opts("cross", right_on=_keys("id"))), "ARGUMENT_INVALID", cross)
    comptime both = "join: give on=, or left_on= and right_on=, not both"
    _check(_refusal(_left(), _right(), _opts(on=_keys("id"), left_on=_keys("id"))), "ARGUMENT_INVALID", both)
    _check(_refusal(_left(), _right(), _opts(on=_keys("id"), right_on=_keys("id"))), "ARGUMENT_INVALID", both)
    comptime none = "join: give the keys with on=, or with left_on= and right_on="
    _check(_refusal(_left(), _right(), _opts()), "ARGUMENT_INVALID", none)
    _check(_refusal(_left(), _right(), _opts(left_on=_keys("id"))), "ARGUMENT_INVALID", none)
    _check(_refusal(_left(), _right(), _opts(right_on=_keys("id"))), "ARGUMENT_INVALID", none)
    _check(_refusal(_left(), _right(), _opts(on=_keys())), "ARGUMENT_INVALID", "join needs at least one column")
    _check(
        _refusal(_left(), _right(), _opts(on=_keys("id", "id"))),
        "ARGUMENT_INVALID",
        "join: the column 'id' is named more than once",
    )
    _check(
        _refusal(_left(), _right(), _opts(on=_keys("w"))),
        "COLUMN_NOT_FOUND",
        'column "w" not found; the columns are: id, name, v',
    )
    _check(
        _refusal(_left(), _right(), _opts(on=_keys("name"))),
        "COLUMN_NOT_FOUND",
        'column "name" not found; the columns are: id, v, w',
    )
    _check(
        _refusal(_left(), _right(), _opts(left_on=_keys("id", "v"), right_on=_keys("id"))),
        "ARGUMENT_INVALID",
        "join: left_on has 2 columns and right_on 1",
    )


def test_join_refuses_keys_of_two_types() raises:
    _check(
        _refusal(_left(), _right(), _opts(left_on=_keys("id"), right_on=_keys("w"))),
        "EXPRESSION_UNSUPPORTED",
        "join: the key 'id' is of type Int64 on the left and 'w' of type String on the right; cast one side to"
        " the other's type first",
    )
    var dated = _node(_fields("day:15", "w:13"))
    _check(
        _refusal(_left(), dated^, _opts(left_on=_keys("id"), right_on=_keys("day"))),
        "EXPRESSION_UNSUPPORTED",
        "join: the key 'id' is of type Int64 on the left and 'day' of type Date on the right; cast one side to"
        " the other's type first",
    )
    # A string and a large string are both polars' String.
    var large = _node(_fields("name:26", "x:5"))
    var p = _joined(_left(), large^, _opts(on=_keys("name")))
    assert_equal(_names(p), "id:5 name:13 v:5 x:5 ")


def test_right_join_refusals() raises:
    _check(
        _refusal(_left(), _right(), _on_id("right")),
        "EXPRESSION_UNSUPPORTED",
        "join: how='right' with the column 'v' on both sides is not supported; rename one side's column first",
    )
    _check(
        _refusal(_left(), _node(_fields("id:5", "w:13")), _opts("right", on=_keys("id"), coalesce=False)),
        "EXPRESSION_UNSUPPORTED",
        "join: how='right' with coalesce=False is not supported",
    )


def test_join_refuses_a_suffixed_name_the_output_has() raises:
    _check(
        _refusal(_node(_fields("id:5", "v:5", "v_right:5")), _node(_fields("id:5", "v:5")), _on_id("inner")),
        "ARGUMENT_INVALID",
        "join: the right column 'v' would be named 'v_right', which the output already has; rename one side's"
        " column first",
    )
    _check(
        _refusal(_node(_fields("id:5", "v:5")), _node(_fields("id:5", "v:5", "v_right:5")), _on_id("inner")),
        "ARGUMENT_INVALID",
        "join: the right column 'v_right' would be named 'v_right', which the output already has; rename one"
        " side's column first",
    )


def test_join_where_refusals() raises:
    _check(
        _refusal(_left(), _right(), where_options(List[Expr](), "")),
        "ARGUMENT_INVALID",
        "join_where needs at least one predicate",
    )
    var agg = List[Expr]()
    agg.append(col("v").sum() > 1)
    _check(
        _refusal(_left(), _right(), where_options(agg^, "_right")),
        "EXPRESSION_UNSUPPORTED",
        "join_where: a predicate compares a row of each frame, and an aggregate in one is not supported;"
        " aggregate first, then join",
    )
    var preds = List[Expr]()
    preds.append(col("v") < 1)
    _check(
        _refusal(_left(), _right(), where_options(preds.copy(), "")),
        "ARGUMENT_INVALID",
        "join_where: suffix must be a non-empty str",
    )
    _check(
        _refusal(_node(_fields("id:5", "id_right:5")), _node(_fields("id:5")), where_options(preds^, "_right")),
        "ARGUMENT_INVALID",
        "join_where: the right column 'id' would be named 'id_right', which the output already has; rename one"
        " side's column first",
    )
    var not_bool = List[Expr]()
    not_bool.append(col("v"))
    _check(
        _refusal(_left(), _right(), where_options(not_bool^, "_right")),
        "EXPRESSION_UNSUPPORTED",
        'join_where keeps the rows where a Boolean expression is true; col("v") is Int64',
    )


# --- concat -----------------------------------------------------------------------


def test_concat_is_a_union_of_its_inputs() raises:
    var p = union_all(_two(_left(), _left()), "vertical").plan.copy()
    assert_equal(p._oneof0_case, 10)
    assert_equal(len(p.union_all[0].children), 2)
    assert_equal(_names(p), "id:5 name:13 v:5 ")
    assert_equal(p.union_all[0].children[1]._oneof0_case, 1)
    var one = union_all(_one(_left()), "vertical").plan.copy()
    assert_equal(one._oneof0_case, 1)


def test_concat_refusals() raises:
    _check(
        _union_refusal(List[Node](), "horizontal"),
        "EXPRESSION_UNSUPPORTED",
        "concat: how='horizontal' is not supported; only how='vertical' is",
    )
    _check(_union_refusal(List[Node]()), "ARGUMENT_INVALID", "concat needs at least one frame")
    _check(
        _union_refusal(_two(_left(), _node(_fields("id:5", "v:5", "name:13")))),
        "EXPRESSION_UNSUPPORTED",
        "concat: frame 1 has the columns (id, v, name) and frame 0 has (id, name, v); how='vertical' needs the"
        " same names in the same order",
    )
    _check(
        _union_refusal(_two(_left(), _node(_fields("id:5", "name:13")))),
        "EXPRESSION_UNSUPPORTED",
        "concat: frame 1 has the columns (id, name) and frame 0 has (id, name, v); how='vertical' needs the same"
        " names in the same order",
    )
    _check(
        _union_refusal(_two(_left(), _node(_fields("id:5", "name:5", "v:5")))),
        "EXPRESSION_UNSUPPORTED",
        "concat: the column 'name' is of type Int64 in frame 1 and String in frame 0; cast it to one type first",
    )
    var nullable = _fields("id:5", "name:13", "v:5")
    nullable[2].nullable = True
    _check(
        _union_refusal(_two(_left(), _node(nullable^))),
        "EXPRESSION_UNSUPPORTED",
        "Union: the column 'v' of input 1 has Arrow type id 5 and nullable True, and the first input's has 5 and"
        " False; the engine's union takes inputs of one schema, so cast the columns to one type first",
    )
    _check(
        _union_refusal(_two(_left(), _node(_fields("id:5", "name:26", "v:5")))),
        "EXPRESSION_UNSUPPORTED",
        "Union: the column 'name' of input 1 has Arrow type id 26 and nullable False, and the first input's has"
        " 13 and False; the engine's union takes inputs of one schema, so cast the columns to one type first",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
