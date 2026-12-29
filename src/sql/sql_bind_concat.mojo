# =============================================================================
# sql/sql_bind_concat.mojo
#   The `||` operator's binder helpers: the refusal of an operand provably not
#   a string, and the STRING-typed NULL a bare NULL operand binds to.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.schema import Schema
from plan_expr.expr import COL_SIDE_NONE, EXPR_COL_REF, Expr
from plan_expr.expr_walk import (
    PlanColRefFields, walk_expr_field,
)
from plan_expr.scalar_value import ScalarValue
from sql.sql_ast import SXOP_CONCAT, SX_BINARY, SX_NULL, SqlExpr


# `||` is `concat_null_propagating` (plan_expr/scalar_desugar): a CASE that is
# the STRING-typed NULL when an operand is NULL and the NULL-skipping
# `concat()` otherwise, one CASE for a whole chain. DuckDB casts a non-string
# operand to VARCHAR; the plan's concat takes STRING operands only, so an
# operand PROVABLY of another type is refused by name (`_is_non_string_typed`)
# and the user writes the CAST. An operand whose type the binder cannot see
# (an outer reference, an aggregate hoisted to a later stage) is passed on.

comptime _CONCAT_OPERAND_REFUSAL = (
    "SQL not supported: the `||` operator over a non-STRING operand. DuckDB"
    " casts it to VARCHAR; this engine's concat takes STRING operands only, so"
    " cast it first with CAST(x AS VARCHAR)"
)


def _is_non_string_typed(e: Expr, typing: Schema) -> Bool:
    """`e`'s value is PROVABLY neither a string (STRING / LARGE_STRING / a
    dictionary, whose values this check cannot see) nor a NULL-typed one.
    A correlated body's OUTER reference (a side-qualified column) is not
    typed here: `typing` is the inner relation's schema, where the same name
    can be another column."""
    if e.tag == EXPR_COL_REF and e.col_ref_side() != COL_SIDE_NONE:
        return False
    var missing = String("")
    var t = walk_expr_field[PlanColRefFields](e, typing, missing).arrow_type
    if missing.byte_length() > 0 or t == ArrowType.NULL:
        return False
    return not (
        t == ArrowType.STRING
        or t == ArrowType.LARGE_STRING
        or t == ArrowType.DICTIONARY
    )


comptime CONCAT_NULL_LEFT = 1
comptime CONCAT_NULL_RIGHT = 2


def _concat_null_operands(sx: SqlExpr) -> Int:
    """Which operands of `a || b` are the bare NULL keyword: CONCAT_NULL_LEFT,
    CONCAT_NULL_RIGHT, both added, or 0 (also for every other operator).

    DuckDB types such a NULL as VARCHAR and answers NULL (`'a' || NULL`). Each
    SX_BINARY site binds that operand as the plan's STRING-typed NULL
    (`ScalarValue.null_string`) instead of refusing the bare NULL, and binds
    the other operand with its own walker."""
    if sx.tag != SX_BINARY or sx.op != SXOP_CONCAT:
        return 0
    var sides = 0
    if sx._binary.value().left[].tag == SX_NULL:
        sides += CONCAT_NULL_LEFT
    if sx._binary.value().right[].tag == SX_NULL:
        sides += CONCAT_NULL_RIGHT
    return sides


def _string_null_operand() -> Expr:
    """The bound form of a bare NULL operand of `||` (`_concat_null_operands`)."""
    return Expr.literal(ScalarValue.null_string())
