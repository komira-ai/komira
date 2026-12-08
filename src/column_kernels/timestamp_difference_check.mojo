# =============================================================================
# timestamp_difference_check — `field_for_expr`'s refusal of a timestamp less
# a timestamp of another unit
# =============================================================================
#
# The field walk cannot raise, so it types such a pair by its generic path;
# `field_for_expr` (compiler_helpers.mojo) calls `refuse_mixed_unit_difference`
# so that the declared type of the expression is refused by name instead.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.schema import Schema
from plan_expr.expr import Expr, EXPR_ALIAS, EXPR_BINARY_OP, BIN_SUB
from plan_expr.expr_walk import walk_expr_field, ExecColRefFields
from plan_expr.timestamp_difference import (
    timestamp_difference_type,
    timestamp_unit_mismatch,
)


def refuse_mixed_unit_difference(expr: Expr, schema: Schema) raises:
    """Raise when `expr` (under any aliases) subtracts two timestamps of
    different units, which have no duration type."""
    if expr.tag == EXPR_ALIAS:
        refuse_mixed_unit_difference(expr.alias_child_ref(), schema)
        return
    if expr.tag != EXPR_BINARY_OP or expr.binary_op() != BIN_SUB:
        return
    var missing = String("")
    var lt = walk_expr_field[ExecColRefFields](
        expr.binary_left_ref(), schema, missing
    ).arrow_type
    var rt = walk_expr_field[ExecColRefFields](
        expr.binary_right_ref(), schema, missing
    ).arrow_type
    if (
        lt.is_timestamp()
        and rt.is_timestamp()
        and timestamp_difference_type(lt, rt) == ArrowType.NULL
    ):
        raise Error(timestamp_unit_mismatch(lt, rt))
