# =============================================================================
# sqlite_pushdown — the conditions a table scan offers its reader, from the
# predicate the engine's request carries.
# =============================================================================
#
# docs/design/database_source.md, "Pushdown". The request's predicate is the
# conjuncts the kind's gate accepted, and the engine applies its whole filter
# again above the scan, so a conjunct offered here only has to keep every row
# komira keeps. Each conjunct of the AND becomes one SqliteCondition when it is
#
#   <column> <op> <literal>, or <literal> <op> <column> (written with the
#                            op flipped), op one of =, <>, <, <=, >, >=
#   <column> IN (<literals>), with at least one literal and no NULL
#
# where the column is a plain (not side-qualified) column of the binding's
# schema and every literal is of the column's type: an integer literal that
# fits int64 for an INT64 (BIGINT) column, a string literal for a STRING
# (VARCHAR) column. Everything else is not offered: a float, date, timestamp
# or blob column; a NULL, float, bool or uint64 literal; an OR, a NOT, an IS
# NULL, arithmetic, two columns, two literals. The reader then writes only the
# offered conditions that are exact on the file's declared types and text
# encoding (db_sqlite's sqlite_condition.mojo), so the binding's types decide
# what is offered and the file's declarations decide what is written.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.schema import Schema
from db_sqlite import (
    SQLITE_OP_EQ,
    SQLITE_OP_GE,
    SQLITE_OP_GT,
    SQLITE_OP_LE,
    SQLITE_OP_LT,
    SQLITE_OP_NE,
    SqliteArg,
    SqliteCondition,
)
from plan_expr.expr import (
    BIN_EQ,
    BIN_GE,
    BIN_GT,
    BIN_LE,
    BIN_LT,
    BIN_NE,
    COL_SIDE_NONE,
    EXPR_BINARY_OP,
    EXPR_COL_REF,
    EXPR_IN_LIST,
    EXPR_LITERAL,
    Expr,
)
from plan_expr.expr_helpers import flatten_and_conjuncts
from plan_expr.scalar_value import ScalarValue


def _sqlite_op(op: UInt8) -> Int:
    """The reader's op for a comparison, or -1 for any other operator."""
    if op == BIN_EQ:
        return SQLITE_OP_EQ
    if op == BIN_NE:
        return SQLITE_OP_NE
    if op == BIN_LT:
        return SQLITE_OP_LT
    if op == BIN_LE:
        return SQLITE_OP_LE
    if op == BIN_GT:
        return SQLITE_OP_GT
    if op == BIN_GE:
        return SQLITE_OP_GE
    return -1


def _flipped(op: Int) -> Int:
    """`literal <op> column` is `column <flipped> literal`."""
    if op == SQLITE_OP_LT:
        return SQLITE_OP_GT
    if op == SQLITE_OP_LE:
        return SQLITE_OP_GE
    if op == SQLITE_OP_GT:
        return SQLITE_OP_LT
    if op == SQLITE_OP_GE:
        return SQLITE_OP_LE
    return op


def _column(schema: Schema, e: Expr) -> Optional[Int]:
    """The schema index of `e` when it is a plain column of `schema`."""
    if e.tag != EXPR_COL_REF or e.col_ref_side() != COL_SIDE_NONE:
        return None
    var name = e.col_ref_name()
    for i in range(schema.num_columns()):
        if schema.field_name(i) == name:
            return i
    return None


def _value(t: ArrowType, v: ScalarValue) -> Optional[SqliteArg]:
    """`v` bound for a column of Arrow type `t`, when it is of that type."""
    if t == ArrowType.INT64 and v.fits_int64_family():
        return SqliteArg.integer(v.int_val)
    if t == ArrowType.STRING and v.is_string():
        return SqliteArg.text(v.string_val)
    return None


def _comparison(schema: Schema, e: Expr) -> Optional[SqliteCondition]:
    var op = _sqlite_op(e.binary_op())
    if op < 0:
        return None
    ref left = e.binary_left_ref()
    ref right = e.binary_right_ref()
    var at = _column(schema, left)
    var lit = right.copy()
    if not at:
        at = _column(schema, right)
        lit = left.copy()
        op = _flipped(op)
    if not at or lit.tag != EXPR_LITERAL:
        return None
    var c = at.value()
    var v = _value(schema.field_arrow_type(c), lit.literal_value())
    if not v:
        return None
    return SqliteCondition.compare(schema.field_name(c), op, v.take())


def _in_list(schema: Schema, e: Expr) -> Optional[SqliteCondition]:
    var at = _column(schema, e.in_list_child_ref())
    if not at:
        return None
    var c = at.value()
    ref literals = e.in_list_values_ref()
    if len(literals) == 0:
        return None
    var values = List[SqliteArg]()
    for i in range(len(literals)):
        var v = _value(schema.field_arrow_type(c), literals[i])
        if not v:
            return None
        values.append(v.take())
    return SqliteCondition.one_of(schema.field_name(c), values^)


def _pushed_conditions(schema: Schema, predicate: Expr) -> List[SqliteCondition]:
    """The conditions offered for `predicate` over a binding of `schema`, one
    per conjunct that has the shape of the module header, in conjunct
    order."""
    var out = List[SqliteCondition]()
    var conj = flatten_and_conjuncts(predicate)
    for i in range(len(conj)):
        ref e = conj[i]
        var cond: Optional[SqliteCondition] = None
        if e.tag == EXPR_BINARY_OP:
            cond = _comparison(schema, e)
        elif e.tag == EXPR_IN_LIST:
            cond = _in_list(schema, e)
        if cond:
            out.append(cond.take())
    return out^
