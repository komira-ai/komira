# =============================================================================
# Rule 17, `select_join_build_side`: every build-side decision and the
# STRING-payload override.
# =============================================================================
#
# The rule RECORDS its decision in `JoinData.build_side` and changes nothing
# else: it builds LEFT on an INNER join whose left side is strictly cheaper
# (subject to the STRING-payload override); every other join it reaches,
# of every other join type, builds RIGHT (docs/design/optimized_plan.md §5.2
# admits LEFT with RIGHT, FULL, SEMI or ANTI in no contract version yet). The
# operands, join type, keys and output schema stay as they came in.
#
# THE NO-REWRITE PIN. `_assert_only_build_side_changed` clears `build_side`
# on the rule's output and requires the result to hash exactly like the
# input, so any operand exchange, added Project or join-type flip goes red.
# Mutant: restore the old exchange (swap the operands and re-project) in
# `select_join_build_side_inplace` — every test that records LEFT fails, on the
# tag (a Project), the left scan path, or the hash pin. Each test names the
# defect it catches.
# =============================================================================

from std.memory import OwnedPointer
from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from plan_expr.expr import Expr, BIN_LT, BIN_GT, BIN_OR
from plan_expr.scalar_value import ScalarValue
from plan_expr.partition_expr import PartitionExpr
from plan_ir.logical_plan import (
    LogicalPlan,
    ExprArray,
    AggExprArray,
    AsofTolerance,
    ASOF_BACKWARD,
    EXCHANGE_KIND_GATHER,
    PLAN_PARTITION_BY,
    PLAN_PARTITION_TOPN,
    PLAN_ASOF_JOIN,
    PLAN_UNION,
    PLAN_VIEW_REF,
    PLAN_CSE_REF,
    PLAN_CAST_TO_VARCHAR,
    PLAN_EXCHANGE,
    PLAN_UNNEST,
    PLAN_FILTER,
    PLAN_PROJECT,
    PLAN_AGGREGATE,
    PLAN_JOIN,
    PLAN_SORT,
    PLAN_LIMIT,
    PLAN_DISTINCT,
    PLAN_TOPN,
    PLAN_SCAN,
    SOURCE_PARQUET,
    JOIN_INNER,
    JOIN_LEFT,
    JOIN_RIGHT,
    JOIN_FULL,
    JOIN_SEMI,
    JOIN_ANTI,
    JOIN_CROSS,
    JOIN_ALGO_AUTO,
    JOIN_BUILD_SIDE_LEFT,
    JOIN_BUILD_SIDE_RIGHT,
    JOIN_BUILD_SIDE_UNSET,
)
from optimizer.optimizer_join import (
    select_join_build_side,
    _side_has_wide_string_build_payload,
)


# -----------------------------------------------------------------------------
# Fixtures
# -----------------------------------------------------------------------------


def _int_schema(names: List[String]) -> Schema:
    var sb = SchemaBuilder()
    for i in range(len(names)):
        sb.add_field(Field(names[i], ArrowType.INT64, True))
    return sb.build()


def _scan_rows(path: String, var schema: Schema, rows: Int) -> LogicalPlan:
    return LogicalPlan.scan(
        path, SOURCE_PARQUET, schema^, None, None, Optional[Int](rows)
    )


def _ints(path: String, names: List[String], rows: Int) -> LogicalPlan:
    return _scan_rows(path, _int_schema(names), rows)


def _wide_string(path: String, key: String, rows: Int) -> LogicalPlan:
    """A key plus four payload columns, one of them STRING."""
    var sb = SchemaBuilder()
    sb.add_field(Field(key, ArrowType.INT64, True))
    sb.add_field(Field(path + "_s", ArrowType.STRING, True))
    sb.add_field(Field(path + "_a", ArrowType.INT64, True))
    sb.add_field(Field(path + "_b", ArrowType.INT64, True))
    sb.add_field(Field(path + "_c", ArrowType.INT64, True))
    return _scan_rows(path, sb.build(), rows)


def _join(
    var l: LogicalPlan, var r: LogicalPlan, lk: String, rk: String, jt: UInt8
) -> LogicalPlan:
    var lo: List[String] = [lk]
    var ro: List[String] = [rk]
    return LogicalPlan.join(l^, r^, lo^, ro^, jt)


def _small_left_inner() -> LogicalPlan:
    """INNER(L 10 rows, R 1000 rows): the left side is the cheap one, so the
    rule records LEFT."""
    var ln: List[String] = ["a", "lv"]
    var rn: List[String] = ["b", "rv"]
    return _join(_ints("l", ln, 10), _ints("r", rn, 1000), "a", "b", JOIN_INNER)


def _scan_path(p: LogicalPlan) -> String:
    return p._scan.value()[].source_path


def _names(p: LogicalPlan) -> List[String]:
    var out = List[String]()
    for i in range(p.output_schema.num_columns()):
        out.append(p.output_schema.field_name(i))
    return out^


def _side(p: LogicalPlan) -> Int:
    return Int(p._join.value()[].build_side)


def _assert_only_build_side_changed(
    var out: LogicalPlan, before: UInt64, want_side: UInt8
) raises:
    """`out` is a join carrying `want_side`, and with every join's build side
    cleared it hashes exactly like the input did (`before`). Catches the rule
    exchanging operands, adding a Project, flipping a join type or rebuilding
    a child in any way the render can see."""
    assert_equal(Int(out.tag), Int(PLAN_JOIN))
    assert_equal(_side(out), Int(want_side))
    _assert_every_join_decided(out, "rule output")
    _clear_build_sides(out)
    assert_equal(out.structural_hash(), before)


def _count_undecided_joins(p: LogicalPlan) raises -> Int:
    """How many PLAN_JOIN nodes in `p` still carry `JOIN_BUILD_SIDE_UNSET`.
    Walks every node kind that has children, and RAISES on a tag it has no
    arm for, so a fixture that grows a new node kind cannot hide a join from
    the check."""
    if p.tag == PLAN_JOIN:
        var n = 0
        if p._join.value()[].build_side == JOIN_BUILD_SIDE_UNSET:
            n = 1
        return (
            n
            + _count_undecided_joins(p._join.value()[].left[])
            + _count_undecided_joins(p._join.value()[].right[])
        )
    if p.tag == PLAN_SCAN:
        return 0
    if p.tag == PLAN_FILTER:
        return _count_undecided_joins(p._filter.value()[].child[])
    if p.tag == PLAN_PROJECT:
        return _count_undecided_joins(p._project.value()[].child[])
    if p.tag == PLAN_AGGREGATE:
        return _count_undecided_joins(p._aggregate.value()[].child[])
    if p.tag == PLAN_SORT:
        return _count_undecided_joins(p._sort.value()[].child[])
    if p.tag == PLAN_LIMIT:
        return _count_undecided_joins(p._limit.value()[].child[])
    if p.tag == PLAN_DISTINCT:
        return _count_undecided_joins(p._distinct.value()[].child[])
    if p.tag == PLAN_TOPN:
        return _count_undecided_joins(p._topn.value()[].child[])
    if p.tag == PLAN_PARTITION_BY:
        return _count_undecided_joins(p._partition_by.value()[].child[])
    if p.tag == PLAN_PARTITION_TOPN:
        return _count_undecided_joins(p._partition_topn.value()[].child[])
    if p.tag == PLAN_ASOF_JOIN:
        return (
            _count_undecided_joins(p._asof_join.value()[].left[])
            + _count_undecided_joins(p._asof_join.value()[].right[])
        )
    if p.tag == PLAN_UNION:
        var n = 0
        for i in range(p._union.value()[].num_children()):
            n += _count_undecided_joins(p._union.value()[].children[i][])
        return n
    if p.tag == PLAN_CAST_TO_VARCHAR:
        return _count_undecided_joins(p._cast_to_varchar.value()[].child[])
    if p.tag == PLAN_EXCHANGE:
        return _count_undecided_joins(p._exchange.value()[].child[])
    if p.tag == PLAN_UNNEST:
        return _count_undecided_joins(p._unnest.value()[].child[])
    if p.tag == PLAN_VIEW_REF or p.tag == PLAN_CSE_REF:
        return 0
    raise Error("_count_undecided_joins: no arm for plan tag " + String(Int(p.tag)))


def _assert_every_join_decided(p: LogicalPlan, what: String) raises:
    """EVERY JOIN HAS A BUILD SIDE AFTER RULE 17. UNSET is acceptable only in
    a RAW plan; an OPTIMIZED plan must carry a decision on every join
    (docs/design/optimized_plan.md §5.2: `build_side` is required). This is
    the fixture-level form of that check; the post-optimize form over the
    driver's corpus is in `test_optimizer_driver_corpus`."""
    var n = _count_undecided_joins(p)
    assert_equal(n, 0, what + ": " + String(n) + " join(s) left UNSET")


def _clear_build_sides(mut p: LogicalPlan):
    if p.tag == PLAN_JOIN:
        p._join.value()[].build_side = JOIN_BUILD_SIDE_UNSET
        _clear_build_sides(p._join.value()[].left[])
        _clear_build_sides(p._join.value()[].right[])
    elif p.tag == PLAN_FILTER:
        _clear_build_sides(p._filter.value()[].child[])
    elif p.tag == PLAN_PROJECT:
        _clear_build_sides(p._project.value()[].child[])


def _render(e: Expr) -> String:
    var s = String("")
    e.write_to(s)
    return s


def _having(op: UInt8) -> LogicalPlan:
    """Filter(<col> op 1) over Aggregate(g) over a scan: a HAVING shape."""
    var n: List[String] = ["g", "x"]
    var keys = ExprArray()
    keys.append(Expr.col_ref("g"))
    var agg = LogicalPlan.aggregate(keys^, AggExprArray(), _ints("h", n, 1000))
    var pred = Expr.binary(op, Expr.col_ref("g"), Expr.literal(ScalarValue.from_int64(Int64(1))))
    return LogicalPlan.filter(pred^, agg^)


# -----------------------------------------------------------------------------
# INNER
# -----------------------------------------------------------------------------


def test_inner_builds_left_when_the_left_side_is_cheaper() raises:
    """L (10 rows) and R (1000): build on L. The join is left in place: L is
    still the left child, the keys and the output names are unchanged, and no
    Project is added. Catches the cost comparison inverted and the old operand
    exchange restored."""
    var j = _small_left_inner()
    var before = j.structural_hash()
    var out = select_join_build_side(j^)
    assert_equal(_scan_path(out._join.value()[].left[]), "l")
    assert_equal(_scan_path(out._join.value()[].right[]), "r")
    assert_equal(out._join.value()[].left_on[0], "a")
    assert_equal(out._join.value()[].right_on[0], "b")
    var got = _names(out)
    assert_equal(len(got), 4)
    assert_equal(got[0], "a")
    assert_equal(got[1], "lv")
    assert_equal(got[2], "b")
    assert_equal(got[3], "rv")
    _assert_only_build_side_changed(out^, before, JOIN_BUILD_SIDE_LEFT)


def test_inner_with_colliding_names_keeps_every_name_on_its_relation() raises:
    """Both sides have `k` and `val`. Recording the build side moves no
    column: `k` and `val` stay the left relation's, `k_right` and `val_right`
    the right one's, with no aliasing Project. Catches an exchange, which
    migrates the `_right` suffix to the other relation."""
    var n: List[String] = ["k", "val"]
    var j = _join(_ints("l", n, 10), _ints("r", n, 1000), "k", "k", JOIN_INNER)
    var before = j.structural_hash()
    var out = select_join_build_side(j^)
    var got = _names(out)
    assert_equal(got[0], "k")
    assert_equal(got[1], "val")
    assert_equal(got[2], "k_right")
    assert_equal(got[3], "val_right")
    assert_equal(_scan_path(out._join.value()[].left[]), "l")
    _assert_only_build_side_changed(out^, before, JOIN_BUILD_SIDE_LEFT)


def test_inner_builds_right_when_the_right_side_is_cheaper() raises:
    """L (1000) and R (10): build on R, recorded. Catches a decision on the
    wrong side of the comparison and an undecided (UNSET) join left behind."""
    var ln: List[String] = ["a", "lv"]
    var rn: List[String] = ["b", "rv"]
    var j = _join(_ints("l", ln, 1000), _ints("r", rn, 10), "a", "b", JOIN_INNER)
    var before = j.structural_hash()
    var out = select_join_build_side(j^)
    _assert_only_build_side_changed(out^, before, JOIN_BUILD_SIDE_RIGHT)


def test_an_equal_cost_inner_join_builds_right() raises:
    """L and R both 100 rows of two INT64 columns: the costs are equal, and
    only a strictly cheaper left side builds left, so RIGHT. Catches the
    cost comparison `<` widened to `<=`."""
    var ln: List[String] = ["a", "lv"]
    var rn: List[String] = ["b", "rv"]
    var j = _join(_ints("l", ln, 100), _ints("r", rn, 100), "a", "b", JOIN_INNER)
    var before = j.structural_hash()
    var out = select_join_build_side(j^)
    _assert_only_build_side_changed(out^, before, JOIN_BUILD_SIDE_RIGHT)


def test_a_residual_join_builds_right() raises:
    """The residual guard keeps the convention even where the cost would say
    LEFT. Catches the residual guard dropped."""
    var ln: List[String] = ["a", "lv"]
    var rn: List[String] = ["b", "rv"]
    var lo: List[String] = ["a"]
    var ro: List[String] = ["b"]
    var res = Optional[OwnedPointer[Expr]](
        OwnedPointer(Expr.binary(BIN_LT, Expr.col_ref("lv"), Expr.col_ref("rv")))
    )
    var j = LogicalPlan.join(
        _ints("l", ln, 10), _ints("r", rn, 1000), lo^, ro^, JOIN_INNER,
        JOIN_ALGO_AUTO, res^,
    )
    var before = j.structural_hash()
    var out = select_join_build_side(j^)
    _assert_only_build_side_changed(out^, before, JOIN_BUILD_SIDE_RIGHT)


# -----------------------------------------------------------------------------
# The single-key STRING-payload override
# -----------------------------------------------------------------------------


def test_wide_string_payload_predicate() raises:
    """True only for MORE THAN 3 non-key payload columns with a STRING among
    them; key columns, including a STRING key, are not payload. Catches `> 3`
    weakened to `>= 3`, the STRING test dropped, keys counted as payload and
    a STRING key counted as a STRING payload."""
    var keys: List[String] = ["k"]
    var none: List[String] = []
    assert_true(_side_has_wide_string_build_payload(_wide_string("w", "k", 1), keys))
    var sb = SchemaBuilder()
    sb.add_field(Field("k", ArrowType.INT64, True))
    sb.add_field(Field("s", ArrowType.STRING, True))
    sb.add_field(Field("a", ArrowType.INT64, True))
    sb.add_field(Field("b", ArrowType.INT64, True))
    var three = _scan_rows("t", sb.build(), 1)
    assert_false(_side_has_wide_string_build_payload(three, keys))
    # The same side with no key named: k becomes a fourth payload column.
    assert_true(_side_has_wide_string_build_payload(three, none))
    var n: List[String] = ["k", "a", "b", "c", "d"]
    assert_false(_side_has_wide_string_build_payload(_ints("i", n, 1), keys))
    # A STRING key with four INT64 payload columns: the key is not payload,
    # so there is no STRING payload.
    var sk = SchemaBuilder()
    sk.add_field(Field("k", ArrowType.STRING, True))
    sk.add_field(Field("a", ArrowType.INT64, True))
    sk.add_field(Field("b", ArrowType.INT64, True))
    sk.add_field(Field("c", ArrowType.INT64, True))
    sk.add_field(Field("d", ArrowType.INT64, True))
    assert_false(
        _side_has_wide_string_build_payload(_scan_rows("sk", sk.build(), 1), keys)
    )


def test_wide_string_right_side_does_not_build_against_the_cost() raises:
    """R (10 rows) is cheaper and would build, but carries a wide STRING
    payload: build LEFT anyway. Catches the override arm dropped."""
    var ln: List[String] = ["a", "lv"]
    var j = _join(_ints("l", ln, 1000), _wide_string("r", "b", 10), "a", "b", JOIN_INNER)
    var before = j.structural_hash()
    var out = select_join_build_side(j^)
    _assert_only_build_side_changed(out^, before, JOIN_BUILD_SIDE_LEFT)


def test_wide_string_left_side_does_not_build_against_the_cost() raises:
    """L (10 rows) is cheaper so the cost says LEFT, but L carries a wide
    STRING payload: build RIGHT. Catches the keep arm dropped."""
    var rn: List[String] = ["b", "rv"]
    var j = _join(_wide_string("l", "a", 10), _ints("r", rn, 1000), "a", "b", JOIN_INNER)
    var before = j.structural_hash()
    var out = select_join_build_side(j^)
    _assert_only_build_side_changed(out^, before, JOIN_BUILD_SIDE_RIGHT)


def test_both_sides_wide_string_leaves_the_cost_decision() raises:
    """The override cannot help when both sides are wide-STRING: the cost
    decides, in both directions. L cheaper: LEFT, which catches the
    left-side override (build RIGHT) firing when both are wide. R cheaper:
    RIGHT, which catches the right-side override (build LEFT) firing when
    both are wide; the first case cannot see that mutant, since there the
    cost already says LEFT."""
    var j = _join(_wide_string("l", "a", 10), _wide_string("r", "b", 1000), "a", "b", JOIN_INNER)
    var before = j.structural_hash()
    var out = select_join_build_side(j^)
    _assert_only_build_side_changed(out^, before, JOIN_BUILD_SIDE_LEFT)

    var k = _join(_wide_string("l", "a", 1000), _wide_string("r", "b", 10), "a", "b", JOIN_INNER)
    var kb = k.structural_hash()
    _assert_only_build_side_changed(select_join_build_side(k^), kb, JOIN_BUILD_SIDE_RIGHT)


def test_multi_key_join_skips_the_string_override() raises:
    """The STRING override is single-key only, so a two-key join keeps the
    cost decision (L is costlier: RIGHT) even with a wide STRING right side.
    Catches the `len(left_on) == 1` guard dropped."""
    var ln: List[String] = ["a", "a2", "lv"]
    var sb = SchemaBuilder()
    sb.add_field(Field("b", ArrowType.INT64, True))
    sb.add_field(Field("b2", ArrowType.INT64, True))
    sb.add_field(Field("s", ArrowType.STRING, True))
    sb.add_field(Field("x", ArrowType.INT64, True))
    sb.add_field(Field("y", ArrowType.INT64, True))
    sb.add_field(Field("z", ArrowType.INT64, True))
    var lo: List[String] = ["a", "a2"]
    var ro: List[String] = ["b", "b2"]
    var j = LogicalPlan.join(
        _ints("l", ln, 1000), _scan_rows("r", sb.build(), 10), lo^, ro^, JOIN_INNER
    )
    var before = j.structural_hash()
    var out = select_join_build_side(j^)
    _assert_only_build_side_changed(out^, before, JOIN_BUILD_SIDE_RIGHT)


def test_keyless_inner_join_skips_the_string_override() raises:
    """The other side of the single-key gate: an INNER join with no keys and
    a cheaper wide-STRING right side keeps the cost decision (RIGHT). Catches
    the `len(left_on) == 1` guard widened to `<= 1` (the override would then
    build LEFT)."""
    var ln: List[String] = ["a", "lv"]
    var j = LogicalPlan.join(
        _ints("l", ln, 1000), _wide_string("r", "b", 10), List[String](),
        List[String](), JOIN_INNER,
    )
    var before = j.structural_hash()
    var out = select_join_build_side(j^)
    _assert_only_build_side_changed(out^, before, JOIN_BUILD_SIDE_RIGHT)


# -----------------------------------------------------------------------------
# Every other join type builds RIGHT
# -----------------------------------------------------------------------------


def test_every_non_inner_join_with_a_cheaper_left_side_builds_right() raises:
    """LEFT, RIGHT, FULL, SEMI, ANTI and CROSS over (L 10 rows, R 1000 rows):
    the cost favours L for each, and each builds RIGHT, keeping its type and
    operands. Catches any join type other than INNER admitted to the cost
    decision (a RIGHT join building its NULL-supplying left side, a LEFT
    join building its preserved side, ...): the design admits LEFT with
    RIGHT, FULL, SEMI or ANTI in no contract version yet."""
    var types: List[UInt8] = [
        JOIN_LEFT, JOIN_RIGHT, JOIN_FULL, JOIN_SEMI, JOIN_ANTI, JOIN_CROSS
    ]
    var ln: List[String] = ["a", "lv"]
    var rn: List[String] = ["b", "rv"]
    for i in range(len(types)):
        var j = _join(_ints("l", ln, 10), _ints("r", rn, 1000), "a", "b", types[i])
        var before = j.structural_hash()
        var out = select_join_build_side(j^)
        assert_equal(Int(out._join.value()[].join_type), Int(types[i]))
        assert_equal(
            _side(out), Int(JOIN_BUILD_SIDE_RIGHT),
            "join type " + String(Int(types[i])),
        )
        _assert_only_build_side_changed(out^, before, JOIN_BUILD_SIDE_RIGHT)


def test_semi_with_a_having_on_the_left_builds_right() raises:
    """SEMI(HAVING, r): an aggressive HAVING (a comparison) and an OR HAVING
    on the left each build RIGHT, against a plain scan and against each
    other, and the node stays SEMI(having, r) emitting the having side's
    columns. The operand exchange this rule replaced built such a left side
    (turning SEMI(A, B) into SEMI(B, A), which emitted B's columns); a
    recorded LEFT needs a right-semi operator no contract version admits.
    Catches the HAVING-selectivity SEMI arm restored."""
    var rn: List[String] = ["b", "rv"]
    var j = _join(_having(BIN_GT), _ints("r", rn, 10), "g", "b", JOIN_SEMI)
    var before = j.structural_hash()
    var out = select_join_build_side(j^)
    assert_equal(Int(out._join.value()[].join_type), Int(JOIN_SEMI))
    assert_equal(Int(out._join.value()[].left[].tag), Int(PLAN_FILTER))
    assert_equal(_scan_path(out._join.value()[].right[]), "r")
    assert_equal(_names(out)[0], "g")
    _assert_only_build_side_changed(out^, before, JOIN_BUILD_SIDE_RIGHT)

    var o = _join(_having(BIN_OR), _ints("r", rn, 10), "g", "b", JOIN_SEMI)
    var ob = o.structural_hash()
    _assert_only_build_side_changed(select_join_build_side(o^), ob, JOIN_BUILD_SIDE_RIGHT)

    var g = _join(_having(BIN_GT), _having(BIN_OR), "g", "g", JOIN_SEMI)
    var gb = g.structural_hash()
    _assert_only_build_side_changed(select_join_build_side(g^), gb, JOIN_BUILD_SIDE_RIGHT)


def test_the_rule_is_idempotent() raises:
    """A second run records the same sides and changes nothing. Catches a rule
    that reads its own previous decision as a reason to flip."""
    var once = select_join_build_side(_small_left_inner())
    var h = once.structural_hash()
    var twice = select_join_build_side(once^)
    assert_equal(twice.structural_hash(), h)
    assert_equal(_side(twice), Int(JOIN_BUILD_SIDE_LEFT))


def _overwrites(var j: LogicalPlan, stale: UInt8, want: UInt8, what: String) raises:
    """Records `stale` on the root join of `j`, runs the rule, and requires
    `want` with nothing else changed."""
    var before = j.structural_hash()
    j._join.value()[].build_side = stale
    var out = select_join_build_side(j^)
    assert_equal(_side(out), Int(want), what)
    _assert_only_build_side_changed(out^, before, want)


def test_a_stale_inner_decision_is_overwritten() raises:
    """A join can arrive with a build side already recorded: `optimize` run
    again over an optimized plan whose child an in-place pass has changed.
    The rule recomputes; it never keeps a recorded side. Stale LEFT where the
    cost says RIGHT, stale RIGHT where it says LEFT, and the same for each
    STRING-override arm (each recorded against what the override decides),
    and for a join below another join. Catches the rule keeping a stale
    decision (returning the recorded side when it is not UNSET), whether at
    the top of the decision or in the join arm of the walk."""
    var ln: List[String] = ["a", "lv"]
    var rn: List[String] = ["b", "rv"]
    _overwrites(
        _join(_ints("l", ln, 1000), _ints("r", rn, 10), "a", "b", JOIN_INNER),
        JOIN_BUILD_SIDE_LEFT, JOIN_BUILD_SIDE_RIGHT, "cost RIGHT, stale LEFT",
    )
    _overwrites(
        _small_left_inner(),
        JOIN_BUILD_SIDE_RIGHT, JOIN_BUILD_SIDE_LEFT, "cost LEFT, stale RIGHT",
    )
    _overwrites(
        _join(_ints("l", ln, 1000), _wide_string("r", "b", 10), "a", "b", JOIN_INNER),
        JOIN_BUILD_SIDE_RIGHT, JOIN_BUILD_SIDE_LEFT, "wide right, stale RIGHT",
    )
    _overwrites(
        _join(_wide_string("l", "a", 10), _ints("r", rn, 1000), "a", "b", JOIN_INNER),
        JOIN_BUILD_SIDE_LEFT, JOIN_BUILD_SIDE_RIGHT, "wide left, stale LEFT",
    )
    _overwrites(
        _join(_wide_string("l", "a", 1000), _wide_string("r", "b", 10), "a", "b", JOIN_INNER),
        JOIN_BUILD_SIDE_LEFT, JOIN_BUILD_SIDE_RIGHT, "both wide, stale LEFT",
    )

    # A stale decision on a join below a join: the child is recomputed too.
    var xn: List[String] = ["x", "xv"]
    var inner = _small_left_inner()
    var j = _join(inner^, _ints("x", xn, 1000000), "a", "x", JOIN_INNER)
    var before = j.structural_hash()
    j._join.value()[].left[]._join.value()[].build_side = JOIN_BUILD_SIDE_RIGHT
    var out = select_join_build_side(j^)
    assert_equal(
        _side(out._join.value()[].left[]), Int(JOIN_BUILD_SIDE_LEFT),
        "child join: cost LEFT, stale RIGHT",
    )
    _clear_build_sides(out)
    assert_equal(out.structural_hash(), before)


def test_a_stale_left_on_a_right_only_join_is_overwritten() raises:
    """Every join the rule must build RIGHT, arriving with LEFT recorded:
    each non-INNER join type, and an INNER join with a residual, both over a
    cheaper left side. Catches the residual guard or the non-INNER fall-
    through keeping a stale decision instead of returning RIGHT (a stale
    LEFT kept on such a join is a pair the design admits in no contract
    version)."""
    var types: List[UInt8] = [
        JOIN_LEFT, JOIN_RIGHT, JOIN_FULL, JOIN_SEMI, JOIN_ANTI, JOIN_CROSS
    ]
    var ln: List[String] = ["a", "lv"]
    var rn: List[String] = ["b", "rv"]
    for i in range(len(types)):
        _overwrites(
            _join(_ints("l", ln, 10), _ints("r", rn, 1000), "a", "b", types[i]),
            JOIN_BUILD_SIDE_LEFT, JOIN_BUILD_SIDE_RIGHT,
            "join type " + String(Int(types[i])) + ", stale LEFT",
        )
    var lo: List[String] = ["a"]
    var ro: List[String] = ["b"]
    var res = Optional[OwnedPointer[Expr]](
        OwnedPointer(Expr.binary(BIN_LT, Expr.col_ref("lv"), Expr.col_ref("rv")))
    )
    _overwrites(
        LogicalPlan.join(
            _ints("l", ln, 10), _ints("r", rn, 1000), lo^, ro^, JOIN_INNER,
            JOIN_ALGO_AUTO, res^,
        ),
        JOIN_BUILD_SIDE_LEFT, JOIN_BUILD_SIDE_RIGHT, "residual, stale LEFT",
    )


# -----------------------------------------------------------------------------
# The recursion arms
# -----------------------------------------------------------------------------


def test_every_wrapper_reaches_a_join_below_it() raises:
    """Filter, Project, Aggregate, Sort, Limit, Distinct and TopN each recurse
    into their child, whose join gets LEFT recorded and stays a join. Catches
    a recursion arm dropped."""
    var f = select_join_build_side(LogicalPlan.filter(Expr.col_ref("a"), _small_left_inner()))
    assert_equal(_side(f._filter.value()[].child[]), Int(JOIN_BUILD_SIDE_LEFT))
    _assert_every_join_decided(f, "filter")

    var pe = ExprArray()
    pe.append(Expr.col_ref("a"))
    var p = select_join_build_side(LogicalPlan.project(pe^, _small_left_inner()))
    assert_equal(_side(p._project.value()[].child[]), Int(JOIN_BUILD_SIDE_LEFT))

    var keys = ExprArray()
    keys.append(Expr.col_ref("a"))
    var a = select_join_build_side(LogicalPlan.aggregate(keys^, AggExprArray(), _small_left_inner()))
    assert_equal(_side(a._aggregate.value()[].child[]), Int(JOIN_BUILD_SIDE_LEFT))

    var sk: List[String] = ["a"]
    var sd: List[Bool] = [False]
    var s = select_join_build_side(LogicalPlan.sort(sk^, sd^, _small_left_inner()))
    assert_equal(_side(s._sort.value()[].child[]), Int(JOIN_BUILD_SIDE_LEFT))

    var l = select_join_build_side(LogicalPlan.limit(4, _small_left_inner()))
    assert_equal(_side(l._limit.value()[].child[]), Int(JOIN_BUILD_SIDE_LEFT))

    var d = select_join_build_side(LogicalPlan.distinct(None, _small_left_inner()))
    assert_equal(_side(d._distinct.value()[].child[]), Int(JOIN_BUILD_SIDE_LEFT))

    var tk: List[String] = ["a"]
    var td: List[Bool] = [False]
    var t = select_join_build_side(LogicalPlan.topn(tk^, td^, 2, _small_left_inner()))
    assert_equal(_side(t._topn.value()[].child[]), Int(JOIN_BUILD_SIDE_LEFT))
    _assert_every_join_decided(p, "project")
    _assert_every_join_decided(a, "aggregate")
    _assert_every_join_decided(s, "sort")
    _assert_every_join_decided(l, "limit")
    _assert_every_join_decided(d, "distinct")
    _assert_every_join_decided(t, "topn")


def _two_joins_union() -> LogicalPlan:
    var a = _small_left_inner()
    var schema = a.output_schema.copy()
    var kids = List[OwnedPointer[LogicalPlan]]()
    kids.append(OwnedPointer(a^))
    kids.append(OwnedPointer(_small_left_inner()))
    return LogicalPlan.union(kids^, schema^)


def test_every_node_with_children_reaches_a_join_below_it() raises:
    """PartitionBy, PartitionTopN, an as-of join (both inputs), a Union (every
    branch), CastToVarchar and an Exchange each recurse into their children,
    whose joins get LEFT recorded. Catches a recursion arm missing: the join
    below it keeps UNSET, which an OPTIMIZED plan may not carry (the walk
    reached none of these six before this arm list; a window over a join was
    left undecided)."""
    var pk: List[String] = ["a"]
    var ok: List[String] = ["a"]
    var desc: List[Bool] = [False]
    var pe = List[PartitionExpr]()
    pe.append(PartitionExpr.row_number())
    var pb = select_join_build_side(
        LogicalPlan.partition_by(pk^, ok^, desc^, pe^, _small_left_inner())
    )
    assert_equal(Int(pb.tag), Int(PLAN_PARTITION_BY))
    assert_equal(_side(pb._partition_by.value()[].child[]), Int(JOIN_BUILD_SIDE_LEFT))
    _assert_every_join_decided(pb, "partition_by")

    var tpk: List[String] = ["a"]
    var tsk: List[String] = ["a"]
    var tdesc: List[Bool] = [False]
    var pt = select_join_build_side(
        LogicalPlan.partition_topn(tpk^, tsk^, tdesc^, 1, _small_left_inner())
    )
    assert_equal(_side(pt._partition_topn.value()[].child[]), Int(JOIN_BUILD_SIDE_LEFT))
    _assert_every_join_decided(pt, "partition_topn")

    var aj = select_join_build_side(
        LogicalPlan.asof_join(
            _small_left_inner(), _small_left_inner(), List[String](),
            List[String](), String("a"), String("a"), ASOF_BACKWARD,
            AsofTolerance.none(),
        )
    )
    assert_equal(Int(aj.tag), Int(PLAN_ASOF_JOIN))
    assert_equal(_side(aj._asof_join.value()[].left[]), Int(JOIN_BUILD_SIDE_LEFT))
    assert_equal(_side(aj._asof_join.value()[].right[]), Int(JOIN_BUILD_SIDE_LEFT))
    _assert_every_join_decided(aj, "asof_join")

    var u = select_join_build_side(_two_joins_union())
    assert_equal(_side(u._union.value()[].children[0][]), Int(JOIN_BUILD_SIDE_LEFT))
    assert_equal(_side(u._union.value()[].children[1][]), Int(JOIN_BUILD_SIDE_LEFT))
    _assert_every_join_decided(u, "union")

    var c = select_join_build_side(LogicalPlan.cast_to_varchar(_small_left_inner()))
    assert_equal(_side(c._cast_to_varchar.value()[].child[]), Int(JOIN_BUILD_SIDE_LEFT))
    _assert_every_join_decided(c, "cast_to_varchar")

    var x = select_join_build_side(
        LogicalPlan.exchange(_small_left_inner(), EXCHANGE_KIND_GATHER)
    )
    assert_equal(_side(x._exchange.value()[].child[]), Int(JOIN_BUILD_SIDE_LEFT))
    _assert_every_join_decided(x, "exchange")


def test_an_unnest_reaches_the_join_below_it() raises:
    """An Unnest over an INNER join whose cheap left side carries the list
    recurses into the join, which gets LEFT recorded; the Unnest stays the
    root. Catches the Unnest arm missing: the walk would refuse the plan with
    `no arm for plan tag`, which every query holding an unnest reaches (the
    rule is not gated on a join)."""
    var lsb = SchemaBuilder()
    lsb.add_field(Field("a", ArrowType.INT64, True))
    lsb.add_field(Field.list_of("xs", ArrowType.INT64, True))
    var rn: List[String] = ["b", "rv"]
    var j = _join(
        _scan_rows("l", lsb.build(), 10), _ints("r", rn, 1000), "a", "b",
        JOIN_INNER,
    )
    var u = select_join_build_side(LogicalPlan.unnest(j^, String("xs"), False, False))
    assert_equal(Int(u.tag), Int(PLAN_UNNEST))
    assert_equal(_side(u._unnest.value()[].child[]), Int(JOIN_BUILD_SIDE_LEFT))
    _assert_every_join_decided(u, "unnest")


def test_leaves_pass_and_an_unknown_tag_is_refused() raises:
    """A view reference and a CSE reference are leaves: returned with their
    tag. A tag with no arm (the retired id 16) raises, naming the tag, rather
    than being passed over. Catches the leaf arm dropped (the leaves would
    raise) and a fall-through `else` (a join below an unknown node would be
    silently left UNSET)."""
    var n: List[String] = ["a"]
    var v = select_join_build_side(LogicalPlan(PLAN_VIEW_REF, _int_schema(n)))
    assert_equal(Int(v.tag), Int(PLAN_VIEW_REF))
    var c = select_join_build_side(LogicalPlan(PLAN_CSE_REF, _int_schema(n)))
    assert_equal(Int(c.tag), Int(PLAN_CSE_REF))
    var msg = String("")
    try:
        _ = select_join_build_side(LogicalPlan(UInt8(16), _int_schema(n)))
    except e:
        msg = String(e)
    assert_equal(msg, "select_join_build_side: no arm for plan tag 16")


def test_join_children_are_decided_as_well_as_the_parent() raises:
    """A residual parent (RIGHT) still has both child joins decided (LEFT
    each), and nothing moves. Catches the child recursion dropped. (Running
    it after the parent's decision gives the same plan: the decision reads
    no child's build side.)"""
    var lo: List[String] = ["a"]
    var ro: List[String] = ["a"]
    var res = Optional[OwnedPointer[Expr]](OwnedPointer(Expr.col_ref("lv")))
    var j = LogicalPlan.join(
        _small_left_inner(), _small_left_inner(), lo^, ro^, JOIN_INNER,
        JOIN_ALGO_AUTO, res^,
    )
    var before = j.structural_hash()
    var out = select_join_build_side(j^)
    assert_equal(_side(out._join.value()[].left[]), Int(JOIN_BUILD_SIDE_LEFT))
    assert_equal(_side(out._join.value()[].right[]), Int(JOIN_BUILD_SIDE_LEFT))
    _assert_only_build_side_changed(out^, before, JOIN_BUILD_SIDE_RIGHT)


def test_the_decided_check_can_fail() raises:
    """The check is not vacuous: before the rule, a two-level join tree has
    three UNSET joins and the count says so; after it, none. Catches a
    `_count_undecided_joins` that stops at the root or never counts."""
    var lo: List[String] = ["a"]
    var ro: List[String] = ["a"]
    var j = LogicalPlan.join(
        _small_left_inner(), _small_left_inner(), lo^, ro^, JOIN_INNER
    )
    assert_equal(_count_undecided_joins(j), 3)
    var out = select_join_build_side(j^)
    assert_equal(_count_undecided_joins(out), 0)


def test_a_scan_root_is_returned_unchanged() raises:
    """Catches a walk that raises on a leaf or turns it into another node."""
    var n: List[String] = ["a"]
    var out = select_join_build_side(_ints("l", n, 5))
    assert_equal(Int(out.tag), Int(PLAN_SCAN))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
