# =============================================================================
# db_sqlite/sqlite_condition.mojo — SqliteCondition: one condition a table read
# may write into its SELECT, and the rule that decides whether it is written.
# =============================================================================
#
# docs/design/database_source.md, "Pushdown": a condition is written into the
# database's WHERE only when the database then keeps exactly the rows komira's
# own filter keeps; komira applies its whole filter again above the read. Every
# other condition is left out, which is always correct. One outcome differs,
# as the design states: a row holding a value komira would refuse (text in an
# INTEGER column) can be excluded by the database instead of failing the read
# with DATABASE_VALUE_TYPE_MISMATCH. Every row komira does read is kept or
# dropped exactly as its filter would. A condition is
# `column <op> value` (op one of =, <>, <, <=, >, >=) or `column IN (values)`.
#
# WRITTEN, each value bound to its own `?n` (never spliced into the text):
#
#   an INTEGER value, on a column whose declared type gives it INTEGER
#   affinity (contains INT: the column komira reads as BIGINT). The affinity
#   rules here are SQLite's, kept apart from reader_support's type map, which
#   reads a VARCHAR from declared types (JSON) that SQLite gives NUMERIC
#   affinity. Every value komira reads from it is stored as an INTEGER (any other storage class is
#   refused when read), and an INTEGER against a bound INTEGER compares as
#   numbers, as komira does.
#
#     "id" > ?1            "id" IN (?1, ?2)
#
#   a TEXT value, on a column whose declared type gives it TEXT affinity
#   (contains CHAR, CLOB or TEXT, and not INT). Every value komira reads from
#   it is stored as TEXT, and a bound TEXT stays TEXT against it. The column is
#   written with `COLLATE BINARY`, which takes precedence over the column's
#   own collation (NOCASE, RTRIM, or one komira's connection does not have):
#   BINARY compares bytes with memcmp, then length, and pads nothing, which is
#   komira's string order when the file's text is UTF-8. So `=`, `<>` and IN
#   are written in any text encoding (equal strings are equal bytes in UTF-16
#   too), and `<`, `<=`, `>`, `>=` only in a UTF-8 file.
#
#     "name" COLLATE BINARY < ?1       "name" COLLATE BINARY IN (?1, ?2)
#
# LEFT OUT: a REAL, BLOB or mixed value list; a column of any other affinity
# (REAL, NUMERIC, BLOB: komira's DOUBLE, DATE, TIMESTAMP, BLOB, and the
# VARCHAR of a declared type with none of the words above, which SQLite
# compares with NUMERIC affinity); a column the source does not have (names
# compared exactly); an empty IN list; any condition on a view or a virtual
# table, whose columns' affinity and comparisons are not the declared type's;
# and, past the caps below, every further condition.
# =============================================================================

from db_sqlite.reader_support import _quote_identifier
from db_sqlite.sqlite_arg import SqliteArg, _ARG_INTEGER, _ARG_TEXT


comptime SQLITE_OP_EQ = 0
"""`column = value`."""
comptime SQLITE_OP_NE = 1
"""`column <> value`."""
comptime SQLITE_OP_LT = 2
"""`column < value`."""
comptime SQLITE_OP_LE = 3
"""`column <= value`."""
comptime SQLITE_OP_GT = 4
"""`column > value`."""
comptime SQLITE_OP_GE = 5
"""`column >= value`."""
comptime _OP_IN = 6
"""`column IN (values)`: built by `SqliteCondition.one_of` only."""

comptime SQLITE_PUSHED_CONDITIONS_MAX = 64
"""The most conditions one read writes. Each AND deepens the WHERE's
expression tree by one, and SQLite refuses a tree deeper than
SQLITE_MAX_EXPR_DEPTH (1000 by default) when it prepares the statement; 64
keeps far below it."""

comptime SQLITE_PUSHED_VALUES_MAX = 999
"""The most values one read binds: SQLite's default SQLITE_MAX_VARIABLE_NUMBER
before 3.32.0, and the lowest any release has had, so the statement prepares
under any build of the library."""


struct SqliteCondition(Copyable, Movable):
    """One condition on a column of a table read:
    `SqliteCondition.compare("id", SQLITE_OP_GT, SqliteArg.integer(3))` or
    `SqliteCondition.one_of("region", values)`. Whether it is written into the
    read's SELECT is the reader's rule (module header); a condition the rule
    leaves out is not an error."""

    var column: String
    var op: Int
    var values: List[SqliteArg]

    def __init__(out self, column: String, op: Int, var values: List[SqliteArg]):
        self.column = column
        self.op = op
        self.values = values^

    @staticmethod
    def compare(column: String, op: Int, var value: SqliteArg) -> SqliteCondition:
        """`column <op> value`, `op` one of SQLITE_OP_EQ, _NE, _LT, _LE, _GT,
        _GE."""
        var values = List[SqliteArg]()
        values.append(value^)
        return SqliteCondition(column, op, values^)

    @staticmethod
    def one_of(column: String, var values: List[SqliteArg]) -> SqliteCondition:
        """`column IN (values)`."""
        return SqliteCondition(column, _OP_IN, values^)


struct _PushedWhere(Movable):
    """The conditions a read writes: ` WHERE ...` (empty when none) and the
    values bound to its parameters, in order."""

    var sql: String
    var args: List[SqliteArg]

    def __init__(out self):
        self.sql = String()
        self.args = List[SqliteArg]()


def _has_integer_affinity(decl: String) -> Bool:
    """SQLite's first affinity rule: the declared type contains INT."""
    return "INT" in decl.upper()


def _has_text_affinity(decl: String) -> Bool:
    """SQLite's second affinity rule: CHAR, CLOB or TEXT, and not INT."""
    var t = decl.upper()
    if "INT" in t:
        return False
    return "CHAR" in t or "CLOB" in t or "TEXT" in t


def _is_range(op: Int) -> Bool:
    return op == SQLITE_OP_LT or op == SQLITE_OP_LE or op == SQLITE_OP_GT or op == SQLITE_OP_GE


def _op_text(op: Int) -> String:
    if op == SQLITE_OP_EQ:
        return "="
    if op == SQLITE_OP_NE:
        return "<>"
    if op == SQLITE_OP_LT:
        return "<"
    if op == SQLITE_OP_LE:
        return "<="
    if op == SQLITE_OP_GT:
        return ">"
    return ">="


def _is_exact(cond: SqliteCondition, decl: String, utf8: Bool) -> Bool:
    """Whether the database keeps exactly the rows komira keeps for `cond` on
    a column declared `decl` (module header)."""
    var n = len(cond.values)
    if cond.op == _OP_IN:
        if n == 0:
            return False
    elif cond.op >= SQLITE_OP_EQ and cond.op <= SQLITE_OP_GE:
        if n != 1:
            return False
    else:
        return False
    var kind = cond.values[0].kind
    for i in range(n):
        if cond.values[i].kind != kind:
            return False
    if kind == _ARG_INTEGER:
        return _has_integer_affinity(decl)
    if kind == _ARG_TEXT:
        if not _has_text_affinity(decl):
            return False
        return utf8 or not _is_range(cond.op)
    return False


def _column_at(names: List[String], name: String) -> Int:
    for i in range(len(names)):
        if names[i] == name:
            return i
    return -1


def _pushed_where(
    conditions: List[SqliteCondition],
    names: List[String],
    decls: List[String],
    utf8: Bool,
) -> _PushedWhere:
    """The WHERE a read of an ordinary table with columns `names` (declared
    `decls`) writes for `conditions`, in their order, numbering the
    parameters from ?1. `utf8` is whether the file's text encoding is UTF-8.
    The caller writes none into a view or a virtual table."""
    var out = _PushedWhere()
    var written = 0
    for i in range(len(conditions)):
        if written == SQLITE_PUSHED_CONDITIONS_MAX:
            break
        ref cond = conditions[i]
        var at = _column_at(names, cond.column)
        if at < 0:
            continue
        if not _is_exact(cond, decls[at], utf8):
            continue
        if len(out.args) + len(cond.values) > SQLITE_PUSHED_VALUES_MAX:
            continue
        if written == 0:
            out.sql += " WHERE "
        else:
            out.sql += " AND "
        out.sql += _quote_identifier(cond.column)
        if cond.values[0].kind == _ARG_TEXT:
            out.sql += " COLLATE BINARY"
        if cond.op == _OP_IN:
            out.sql += " IN ("
            for j in range(len(cond.values)):
                if j > 0:
                    out.sql += ", "
                out.args.append(cond.values[j].copy())
                out.sql += String("?") + String(len(out.args))
            out.sql += ")"
        else:
            out.args.append(cond.values[0].copy())
            out.sql += (
                String(" ") + _op_text(cond.op) + " ?" + String(len(out.args))
            )
        written += 1
    return out^
