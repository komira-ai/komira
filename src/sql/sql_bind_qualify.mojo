# =============================================================================
# sql/sql_bind_qualify.mojo
#   The QUALIFY clause: a filter over the window results of a SELECT.
# =============================================================================
#
# DuckDB v1.5.3 evaluates QUALIFY after the window functions and before
# DISTINCT, ORDER BY and LIMIT. Its predicate may name:
#
#   * a window function written inline (`QUALIFY row_number() OVER (...) = 1`);
#   * the alias of a SELECT item (`QUALIFY rn = 1`, the item a window or not);
#   * any input column, selected or not.
#
# An identifier that IS an input column is that column even where a SELECT
# alias shares its name (DuckDB: `SELECT id, row_number() OVER (ORDER BY id)
# AS o FROM t QUALIFY o = 1` filters on the input `o`), as in ORDER BY
# expressions (`sql_bind_window_order`).
#
# The window binder (`_bind_window_projection`) puts the filter between the
# last PARTITION BY node and the Project, where every input column and every
# window output is still a column. An inline window is computed under its
# hidden name like a window nested in a SELECT item (`window_hidden_name`),
# and `_bind_scalar` reads it as that column. This module rewrites the
# predicate's SELECT aliases: a window item's alias is its output column, any
# other item's alias is the item's expression.
#
# A QUALIFY with no window function in the SELECT list, the ORDER BY or its
# own predicate is DuckDB's Binder Error, raised here in DuckDB's words.

from containers.slab import Slab

from arrow.schema import Schema
from sql.sql_ast import (
    SX_COLUMN, SX_WINDOW, SelectStmt, SqlAggData, SqlBinaryData, SqlCallData,
    SqlCaseData, SqlExpr,
)
from sql.sql_bind_scope import _schema_has_col
from sql.sql_window_text import contains_window


# DuckDB v1.5.3's Binder Error for a QUALIFY with no window function.
comptime QUALIFY_NEEDS_A_WINDOW = (
    "SQL bind error: at least one window function must appear in the SELECT"
    " column or QUALIFY clause"
)


def _qualify_has_window(stmt: SelectStmt) -> Bool:
    """True iff the statement's QUALIFY predicate holds a window function."""
    if not stmt.qualify_pred:
        return False
    return contains_window(stmt.qualify_pred.value())


def _rewrite_slab(
    src: Slab[SqlExpr], stmt: SelectStmt, schema: Schema
) raises -> Slab[SqlExpr]:
    var out = Slab[SqlExpr]()
    for i in range(len(src)):
        out.append(_qualify_rewrite(src[i], stmt, schema))
    return out^


def _qualify_rewrite(sx: SqlExpr, stmt: SelectStmt, schema: Schema) raises -> SqlExpr:
    """`sx` with every unqualified name that is not an input column of
    `schema` but is a SELECT alias (matched case-insensitively, as DuckDB
    matches names) replaced by that item: a window item by its output column
    (named by the alias), any other item by a copy of its expression. A
    window is kept as written; the window binder computes it."""
    if sx.tag == SX_WINDOW:
        return sx.copy()
    if sx.tag == SX_COLUMN:
        if sx.qualifier == "" and not _schema_has_col(schema, sx.text):
            for j in range(len(stmt.select_items)):
                ref it = stmt.select_items[j]
                if it.is_star or not it.out_alias:
                    continue
                if it.out_alias.value().lower() != sx.text.lower():
                    continue
                if it.expr.tag == SX_WINDOW:
                    return SqlExpr.column(sx.text)
                return it.expr.copy()
        return sx.copy()
    var e = sx.copy()
    if sx._binary:
        e._binary = SqlBinaryData(
            _qualify_rewrite(sx._binary.value().left[], stmt, schema),
            _qualify_rewrite(sx._binary.value().right[], stmt, schema),
        )
    if sx._agg:
        e._agg = SqlAggData(_qualify_rewrite(sx._agg.value().arg[], stmt, schema))
    if sx._call:
        e._call = SqlCallData(_rewrite_slab(sx._call.value().args, stmt, schema))
    if sx._case:
        ref cd = sx._case.value()
        var conds = _rewrite_slab(cd.conds, stmt, schema)
        var results = _rewrite_slab(cd.results, stmt, schema)
        var otherwise = _rewrite_slab(cd.otherwise, stmt, schema)
        e._case = SqlCaseData(conds^, results^, otherwise^)
    return e^
