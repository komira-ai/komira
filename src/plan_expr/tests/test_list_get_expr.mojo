# =============================================================================
# test_list_get_expr.mojo: the `EXPR_LIST_GET` node (a LIST[index] subscript).
#
# The constructor and its accessors, a deep copy, the EXPLAIN text (which is
# plan identity, so it must name the tag and both children in order), the tag
# name, the column-reference walk over both children, and the output Field:
# the list's element type, always nullable, and the NULL placeholder for a
# parent that is not a LIST.
# =============================================================================

from std.collections import Set
from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.arrow_types import ArrowType
from arrow.schema import Schema, SchemaBuilder, Field
from plan_expr.scalar_value import ScalarValue
from plan_expr.expr import (
    Expr,
    EXPR_LIST_GET,
    EXPR_MAP_GET,
    EXPR_TAG_COUNT,
    REGEXP_SPLIT_TO_ARRAY,
    expr_tag_name,
)
from plan_expr.expr_walk import (
    walk_expr_field,
    walk_expr_column_refs,
    ordered_name_sink,
    ExecColRefFields,
    PlanColRefFields,
)


def _schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field.list_of("ls", ArrowType.STRING, True, False))
    sb.add_field(Field.list_of("li", ArrowType.INT64, False, False))
    sb.add_field(Field("s", ArrowType.STRING, True))
    sb.add_field(Field("i", ArrowType.INT64, False))
    var bare = Field("bare", ArrowType.LIST, True)
    sb.add_field(bare^)
    return sb.build()


def _c(name: String) -> Expr:
    return Expr.col_ref(name)


def _lit(v: Int) -> Expr:
    return Expr.literal(ScalarValue.from_int64(Int64(v)))


def _refs(e: Expr) -> String:
    var out = List[String]()
    var sink = ordered_name_sink(out)
    walk_expr_column_refs(e, sink)
    var s = String("")
    for i in range(len(out)):
        if i > 0:
            s += ","
        s += out[i]
    return s^


def _x(e: Expr) raises -> Field:
    var missing = String("")
    var f = walk_expr_field[ExecColRefFields](e, _schema(), missing)
    assert_equal(missing, "")
    return f^


def _p(e: Expr) raises -> Field:
    var missing = String("")
    var f = walk_expr_field[PlanColRefFields](e, _schema(), missing)
    assert_equal(missing, "")
    return f^


def _is(f: Field, name: String, at: ArrowType, nullable: Bool) raises:
    assert_equal(f.name, name)
    assert_true(f.arrow_type == at, String("arrow type of ") + name + ": " + String(f.arrow_type))
    assert_equal(f.nullable, nullable)


def test_the_tag_is_named_and_inside_the_count() raises:
    """The tag has its own name and lies inside `EXPR_TAG_COUNT`, so every
    walker that sizes itself from the count reaches it."""
    assert_equal(Int(EXPR_LIST_GET), 28)
    assert_true(Int(EXPR_LIST_GET) < EXPR_TAG_COUNT)
    assert_equal(expr_tag_name(EXPR_LIST_GET), "EXPR_LIST_GET")


def test_constructor_and_accessors() raises:
    """`Expr.list_get` keeps the parent and the index in their own slots."""
    var e = Expr.list_get(_c("ls"), _c("i"))
    assert_equal(e.tag, EXPR_LIST_GET)
    assert_true(e.is_list_get())
    assert_false(e.is_map_get())
    assert_equal(e.list_get_parent_ref().col_ref_name(), "ls")
    assert_equal(e.list_get_index_ref().col_ref_name(), "i")
    assert_false(Expr.map_get(_c("m"), _c("k")).is_list_get())


def test_copy_is_deep_and_keeps_both_children() raises:
    """A copy carries the payload (an unarmed copy would drop it) with the
    children in the same order."""
    var e = Expr.list_get(_c("ls"), _c("i"))
    var c = e.copy()
    assert_equal(c.tag, EXPR_LIST_GET)
    assert_equal(c.list_get_parent_ref().col_ref_name(), "ls")
    assert_equal(c.list_get_index_ref().col_ref_name(), "i")
    assert_equal(String(c), String(e))


def test_explain_text_names_the_tag_and_both_children_in_order() raises:
    """The render is plan identity: `ListGet(parent, index)`, distinct from
    `MapGet` and from the swapped pair."""
    assert_equal(String(Expr.list_get(_c("ls"), _c("i"))), "ListGet(ColRef(ls), ColRef(i))")
    assert_true(
        String(Expr.list_get(_c("ls"), _c("i")))
        != String(Expr.list_get(_c("i"), _c("ls")))
    )
    assert_true(
        String(Expr.list_get(_c("ls"), _c("i")))
        != String(Expr.map_get(_c("ls"), _c("i")))
    )


def test_column_refs_walk_both_children_in_order() raises:
    """The index may be a column; walking only the parent would prune it."""
    assert_equal(_refs(Expr.list_get(_c("ls"), _c("i"))), "ls,i")
    assert_equal(_refs(Expr.list_get(_c("ls"), _lit(2))), "ls")
    assert_equal(
        _refs(Expr.list_get(Expr.regexp_split_to_array(_c("s"), ","), _c("i"))),
        "s,i",
    )


def test_field_is_the_element_type_and_always_nullable() raises:
    """A LIST<STRING> parent gives a nullable STRING, a LIST<INT64> parent a
    nullable INT64 even when the list and its elements are non-nullable
    (an index out of range gives NULL), under both policies."""
    _is(_x(Expr.list_get(_c("ls"), _lit(1))), "list_get", ArrowType.STRING, True)
    _is(_x(Expr.list_get(_c("li"), _lit(-1))), "list_get", ArrowType.INT64, True)
    _is(_p(Expr.list_get(_c("li"), _c("i"))), "list_get", ArrowType.INT64, True)


def test_field_over_a_split_is_a_string() raises:
    """`string_split(s, d)[i]`: the split's LIST<STRING> types its element."""
    var split = Expr.regexp_split_to_array(_c("s"), ",")
    assert_equal(split.regexp_op(), REGEXP_SPLIT_TO_ARRAY)
    _is(_x(Expr.list_get(split^, _lit(2))), "list_get", ArrowType.STRING, True)


def test_field_of_a_non_list_parent_is_null() raises:
    """A parent that is not a LIST, or a LIST Field with no element child,
    has no element type: the nullable NULL placeholder."""
    _is(_x(Expr.list_get(_c("s"), _lit(1))), "list_get", ArrowType.NULL, True)
    _is(_x(Expr.list_get(_c("bare"), _lit(1))), "list_get", ArrowType.NULL, True)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
