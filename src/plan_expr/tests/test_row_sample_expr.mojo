# =============================================================================
# test_row_sample_expr.mojo — the `EXPR_ROW_SAMPLE` node: a row id hashed under
# a seed, as a sort key, a range test or a mix of two values
# =============================================================================
#
# The render matters beyond display: an expression's render is plan identity
# (`structural_hash` is FNV-1a over it), so a payload field the render leaves
# out lets two different samples share a compiled plan.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from plan_expr.expr import (
    EXPR_ROW_SAMPLE,
    EXPR_TAG_COUNT,
    Expr,
    RSM_IN_RANGE,
    RSM_KEY,
    RSM_MIX,
    RSM_OP_COUNT,
    expr_tag_name,
)
from plan_expr.expr_walk import (
    PlanColRefFields,
    ordered_name_sink,
    walk_expr_column_refs,
    walk_expr_field,
)

comptime _MAX: UInt64 = 0xFFFFFFFFFFFFFFFF


def _text(e: Expr) -> String:
    var out = String()
    e.write_to(out)
    return out^


def _one(op: UInt8, seed: UInt64, lo: UInt64, hi: UInt64, has_hi: Bool, v: UInt32) -> Expr:
    var children = List[Expr]()
    children.append(Expr.col_ref("id"))
    return Expr.row_sample(op, seed, lo, hi, has_hi, v, children^)


def _field(e: Expr, id_nullable: Bool) raises -> Field:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, id_nullable))
    sb.add_field(Field("b", ArrowType.INT64, False))
    var missing = String()
    return walk_expr_field[PlanColRefFields](e, sb.build(), missing)


def test_row_sample_is_named_and_counted() raises:
    """The tag is inside the counted space, last in it, and has its own name;
    the ops are the three the node answers."""
    assert_equal(Int(EXPR_ROW_SAMPLE), 31, "the engine tag")
    assert_equal(Int(EXPR_ROW_SAMPLE), EXPR_TAG_COUNT - 1, "the last tag")
    assert_equal(expr_tag_name(EXPR_ROW_SAMPLE), "EXPR_ROW_SAMPLE", "its name")
    assert_equal(Int(RSM_KEY), 0, "key")
    assert_equal(Int(RSM_IN_RANGE), 1, "in range")
    assert_equal(Int(RSM_MIX), 2, "mix")
    assert_equal(RSM_OP_COUNT, 3, "three ops")


def test_row_sample_accessors_and_copy_keep_every_field() raises:
    """A copy keeps the op, the seed and the upper bound at 2^64-1, the
    bound's presence, the version and every child."""
    var e = Expr.row_sample_in_range(_MAX, UInt64(5), _MAX, True, Expr.col_ref("id"))
    assert_true(e.is_row_sample(), "is_row_sample")
    assert_false(Expr.col_ref("id").is_row_sample(), "a column is not one")
    var c = e.copy()
    assert_equal(Int(c.tag), Int(EXPR_ROW_SAMPLE), "tag")
    assert_equal(Int(c.row_sample_op()), Int(RSM_IN_RANGE), "op")
    assert_true(c.row_sample_seed() == _MAX, "seed")
    assert_true(c.row_sample_lo() == UInt64(5), "lo")
    assert_true(c.row_sample_hi() == _MAX, "hi")
    assert_true(c.row_sample_has_hi(), "has_hi")
    assert_equal(Int(c.row_sample_version()), 1, "version")
    assert_equal(c.row_sample_num_children(), 1, "one child")
    assert_equal(c.row_sample_child_ref(0).col_ref_name(), "id", "child")

    var m = Expr.row_sample_mix(Expr.col_ref("a"), Expr.col_ref("b")).copy()
    assert_equal(Int(m.row_sample_op()), Int(RSM_MIX), "mix op")
    assert_equal(m.row_sample_num_children(), 2, "two children")
    assert_equal(m.row_sample_child_ref(0).col_ref_name(), "a", "first")
    assert_equal(m.row_sample_child_ref(1).col_ref_name(), "b", "second")
    assert_true(m.row_sample_seed() == UInt64(0), "mix seed")
    assert_false(m.row_sample_has_hi(), "mix has no bound")

    var k = Expr.row_sample_key(UInt64(9), Expr.col_ref("id")).copy()
    assert_equal(Int(k.row_sample_op()), Int(RSM_KEY), "key op")
    assert_true(k.row_sample_seed() == UInt64(9), "key seed")


def test_row_sample_render_is_exact_for_each_op() raises:
    """The render names the op, the seed, both bounds (or `none`), the
    version, the child count and the children."""
    assert_equal(
        _text(Expr.row_sample_key(UInt64(7), Expr.col_ref("id"))),
        "RowSample(op=0, seed=7, lo=0, hi=none, v=1, n=1, ColRef(id))",
    )
    assert_equal(
        _text(Expr.row_sample_in_range(UInt64(7), UInt64(2), UInt64(9), True, Expr.col_ref("id"))),
        "RowSample(op=1, seed=7, lo=2, hi=9, v=1, n=1, ColRef(id))",
    )
    assert_equal(
        _text(Expr.row_sample_in_range(UInt64(7), UInt64(2), UInt64(0), False, Expr.col_ref("id"))),
        "RowSample(op=1, seed=7, lo=2, hi=none, v=1, n=1, ColRef(id))",
    )
    assert_equal(
        _text(Expr.row_sample_mix(Expr.col_ref("a"), Expr.col_ref("b"))),
        "RowSample(op=2, seed=0, lo=0, hi=none, v=1, n=2, ColRef(a), ColRef(b))",
    )


def test_row_sample_render_writes_unsigned_values_unsigned() raises:
    """A seed of 2^64-1 renders as that number, not as a negative one."""
    assert_equal(
        _text(Expr.row_sample_key(_MAX, Expr.col_ref("id"))),
        "RowSample(op=0, seed=18446744073709551615, lo=0, hi=none, v=1, n=1, ColRef(id))",
    )


def test_row_sample_render_differs_when_only_one_field_differs() raises:
    """Samples that differ in only the seed, a bound, the bound's presence
    (with a hi of 0 in both), the op, the version or the child order never
    render, and so never hash, alike."""
    var base = _text(_one(RSM_IN_RANGE, UInt64(1), UInt64(2), UInt64(3), True, UInt32(1)))
    assert_equal(base, _text(_one(RSM_IN_RANGE, UInt64(1), UInt64(2), UInt64(3), True, UInt32(1))), "same payload")
    assert_true(base != _text(_one(RSM_IN_RANGE, UInt64(4), UInt64(2), UInt64(3), True, UInt32(1))), "seed")
    assert_true(base != _text(_one(RSM_IN_RANGE, UInt64(1), UInt64(5), UInt64(3), True, UInt32(1))), "lo")
    assert_true(base != _text(_one(RSM_IN_RANGE, UInt64(1), UInt64(2), UInt64(6), True, UInt32(1))), "hi")
    assert_true(
        _text(_one(RSM_IN_RANGE, UInt64(1), UInt64(2), UInt64(0), True, UInt32(1)))
        != _text(_one(RSM_IN_RANGE, UInt64(1), UInt64(2), UInt64(0), False, UInt32(1))),
        "has_hi with hi of 0 in both",
    )
    assert_true(base != _text(_one(RSM_KEY, UInt64(1), UInt64(2), UInt64(3), True, UInt32(1))), "op")
    assert_true(base != _text(_one(RSM_IN_RANGE, UInt64(1), UInt64(2), UInt64(3), True, UInt32(2))), "sample version")
    assert_true(
        _text(Expr.row_sample_mix(Expr.col_ref("a"), Expr.col_ref("b")))
        != _text(Expr.row_sample_mix(Expr.col_ref("b"), Expr.col_ref("a"))),
        "child order",
    )


def test_row_sample_walk_reaches_every_column() raises:
    """The column walk reaches the id under a key and a range test, and both
    columns of a mix (a scan would otherwise prune them)."""
    var names = List[String]()
    var sink = ordered_name_sink(names)
    walk_expr_column_refs(Expr.row_sample_key(UInt64(1), Expr.col_ref("id")), sink)
    walk_expr_column_refs(
        Expr.row_sample_in_range(UInt64(1), UInt64(0), UInt64(0), False, Expr.col_ref("rid")), sink
    )
    walk_expr_column_refs(Expr.row_sample_mix(Expr.col_ref("a"), Expr.col_ref("b")), sink)
    assert_equal(len(names), 4, "four references")
    assert_equal(names[0], "id", "key id")
    assert_equal(names[1], "rid", "range id")
    assert_equal(names[2], "a", "mix first")
    assert_equal(names[3], "b", "mix second")


def test_row_sample_field_types_each_op() raises:
    """KEY and MIX are INT64, IN_RANGE is BOOLEAN, named for the op."""
    var k = _field(Expr.row_sample_key(UInt64(1), Expr.col_ref("id")), False)
    assert_equal(k.name, "row_sample_key", "key name")
    assert_equal(Int(k.arrow_type.type_id), Int(ArrowType.INT64.type_id), "key INT64")
    var r = _field(
        Expr.row_sample_in_range(UInt64(1), UInt64(0), UInt64(0), False, Expr.col_ref("id")), False
    )
    assert_equal(r.name, "row_sample_in_range", "range name")
    assert_equal(Int(r.arrow_type.type_id), Int(ArrowType.BOOL.type_id), "range BOOLEAN")
    var m = _field(Expr.row_sample_mix(Expr.col_ref("id"), Expr.col_ref("b")), False)
    assert_equal(m.name, "row_sample_mix", "mix name")
    assert_equal(Int(m.arrow_type.type_id), Int(ArrowType.INT64.type_id), "mix INT64")


def test_row_sample_field_is_nullable_when_an_operand_is() raises:
    """A NULL operand answers NULL, so the output is nullable exactly when an
    operand is."""
    assert_false(_field(Expr.row_sample_key(UInt64(1), Expr.col_ref("id")), False).nullable, "non-null id")
    assert_true(_field(Expr.row_sample_key(UInt64(1), Expr.col_ref("id")), True).nullable, "nullable id")
    assert_true(
        _field(Expr.row_sample_mix(Expr.col_ref("id"), Expr.col_ref("b")), True).nullable,
        "nullable first of a mix",
    )
    assert_true(
        _field(Expr.row_sample_mix(Expr.col_ref("b"), Expr.col_ref("id")), True).nullable,
        "nullable second of a mix",
    )
    assert_false(
        _field(Expr.row_sample_mix(Expr.col_ref("b"), Expr.col_ref("b")), True).nullable,
        "no nullable operand",
    )


def test_row_sample_field_of_an_op_outside_the_set_is_the_null_fallback() raises:
    """An op no arm knows falls to the unexportable null field, as an unarmed
    tag does."""
    var f = _field(_one(UInt8(9), UInt64(0), UInt64(0), UInt64(0), False, UInt32(1)), False)
    assert_equal(f.name, "expr", "fallback name")
    assert_equal(Int(f.arrow_type.type_id), Int(ArrowType.NULL.type_id), "null type")
    assert_true(f.nullable, "nullable")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
