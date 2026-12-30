# =============================================================================
# sql/sql_bind_subquery.mojo
#   Scalar, EXISTS, IN and NOT IN subquery bodies.
# =============================================================================

from arrow.schema import Schema, SchemaBuilder
from file_binding.parquet_footer_reader import path_has_glob
from plan_expr.agg_expr import (
    AGG_COUNT, AggExpr,
)
from plan_expr.corr_subquery_data import (
    CORR_KIND_EXISTS, CORR_KIND_NOT_EXISTS, CORR_KIND_SCALAR,
)
from plan_expr.expr import (
    BIN_AND, BIN_EQ, BIN_OR, BIN_SUB, COL_SIDE_LEFT, EXPR_BINARY_OP, EXPR_COL_REF, Expr,
    UN_IS_NOT_NULL, UN_IS_NULL,
)
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import (
    AggExprArray, ExprArray, LogicalPlan,
)
from scan_source.source_variant import SOURCE_VARIANT_PARQUET
from sql.sql_bind_interval import (
    INTERVAL_STANDALONE_REFUSAL, interval_date_fold, interval_operand_side,
)
from sql.sql_ast import (
    FromRelation, JK_FULL, JK_LEFT, JK_RIGHT, SUBQ_EXISTS, SUBQ_IN, SUBQ_NOT_IN,
    SXOP_AND, SX_AGG, SX_BINARY, SX_INTERVAL, SX_BOOL, SX_CALL, SX_COLUMN, SX_DATE, SX_FLOAT, SX_INT,
    SX_LIKE, SX_NULL, SX_STAR, SX_STRING, SX_SUBQUERY, SX_TIMESTAMP, SX_UNARY,
    SelectStmt, SqlExpr, TSLIT_AWARE,
)
from sql.sql_bind_fn_args import _date_diff_days
from sql.sql_bind_concat import (
    CONCAT_NULL_LEFT, CONCAT_NULL_RIGHT, _concat_null_operands, _string_null_operand,
)
from sql.sql_bind_ops import (
    _bind_sql_unary, _lower_null_safe, _bind_sql_operator, _bind_like, _BARE_NULL_REFUSAL, _sx_is_big_int,
    _big_int_literal_refusal, _big_int_cmp_serves, _bind_big_int_uint64,
    _is_null_comparison, _null_comparison,
)
from sql.sql_bind_parquet import is_parquet_tvf_kind
from sql.sql_bind_scope import (
    BindScope, CteScope, _RelCols, _build_bind_scope, _date_to_days, _relation_schema,
    _relation_scan,
    _schema_has_col, _visible_qualifiers,
)
from sql.sql_bind_timestamp import _timestamp_literal_micros
from sql.sql_binder import _bind_select
from sql.sql_catalog import SqlCatalog
from sql.sql_fn_table import (
    DSG_DATE_DIFF, FNK_DESUGAR, sql_scalar_fn_spec,
)


def _bind_scalar_subquery_body(body: SelectStmt, catalog: SqlCatalog, cte_scope: CteScope, prebound: List[Expr]) raises -> Expr:
    """Bind one parked scalar-subquery body (SX_SUBQUERY) -> an
    `EXPR_CORRELATED_SUBQUERY` Expr of kind `CORR_KIND_SCALAR` with empty outer
    refs. Called only from `_bind_query`'s pre-bind loop, never from
    `_bind_scalar` (that back-edge would make the two mutually recursive). The
    body binds against the same catalog, CTE scope and already-bound
    lower-index subqueries (`prebound`), so `(SELECT max(x) FROM a_cte)`
    resolves the CTE and a nested subquery resolves its own (lower) index. It
    must project exactly one column.

    The body is uncorrelated: it references only its own FROM relations, never
    an outer column, which the empty `outer_refs` records."""
    var inner = _bind_select(body, catalog, cte_scope, prebound)
    if inner.output_schema.num_columns() != 1:
        raise Error(
            "SQL bind error: a scalar subquery must project exactly one column"
            + " (got " + String(inner.output_schema.num_columns()) + ")"
        )
    var empty_refs = List[String]()
    return Expr.correlated_subquery(inner^, empty_refs^, CORR_KIND_SCALAR)


# =============================================================================
# Predicate subqueries: EXISTS / NOT EXISTS / IN / NOT IN -> SEMI / ANTI
# =============================================================================


@always_inline
def _alias_in(aliases: List[String], q: String) -> Bool:
    var t = q.lower()
    for i in range(len(aliases)):
        if aliases[i] == t:
            return True
    return False


struct _CorrOuter(Movable):
    """The FROM scope a predicate subquery's qualified outer references
    resolve in: that of the statement whose WHERE holds the subquery
    (`known`), or an empty one (`known` False) when no WHERE holds it."""

    var scope: BindScope
    var known: Bool

    def __init__(out self, var scope: BindScope, known: Bool):
        self.scope = scope^
        self.known = known


def _no_outer() -> _CorrOuter:
    """A `_CorrOuter` that knows no outer scope."""
    var sb = SchemaBuilder()
    return _CorrOuter(BindScope(List[_RelCols](), sb.build()), False)


def _where_owner(stmt: SelectStmt, idx: Int) -> Int:
    """Which statement's WHERE holds subquery `idx` (`_where_holds_subquery`):
    -1 for `stmt` itself, `j` for the body of `stmt.subqueries[j]` (a derived
    table, a UNION ALL branch, a subquery predicate), -2 for none (the
    subquery sits in a HAVING, a select item or an outer join's ON, or under a
    CASE or a function call)."""
    if _where_holds_subquery(stmt, idx):
        return -1
    for j in range(len(stmt.subqueries)):
        if _where_holds_subquery(stmt.subqueries[j].body, idx):
            return j
    return -2


def _corr_outer_of(
    stmt: SelectStmt, idx: Int, catalog: SqlCatalog, cte_scope: CteScope
) raises -> _CorrOuter:
    """The `_CorrOuter` of predicate subquery `idx`: the FROM scope of the
    statement `_where_owner` names, built as that statement's own WHERE binds
    against it (`_build_bind_scope`). Only the immediately enclosing FROM: a
    qualifier that only a FROM two levels out answers to is not found there."""
    var owner = _where_owner(stmt, idx)
    if owner == -1:
        return _CorrOuter(
            _build_bind_scope(stmt.from_tables, stmt.joins, catalog, cte_scope), True
        )
    if owner >= 0:
        ref b = stmt.subqueries[owner].body
        return _CorrOuter(_build_bind_scope(b.from_tables, b.joins, catalog, cte_scope), True)
    return _no_outer()


def _dedup_names(names: List[String]) -> List[String]:
    var out = List[String]()
    for i in range(len(names)):
        var seen = False
        for j in range(len(out)):
            if out[j] == names[i]:
                seen = True
                break
        if not seen:
            out.append(String(names[i]))
    return out^


def _bind_corr_scalar(
    sx: SqlExpr,
    inner_schema: Schema,
    inner_aliases: List[String],
    outer: _CorrOuter,
    mut outer_refs: List[String],
    catalog: SqlCatalog,
    cte_scope: CteScope,
    prebound: List[Expr],
) raises -> Expr:
    """Bind a correlated subquery's inner predicate. A column is inner (a plain
    col_ref, schema-checked against `inner_schema`) when its qualifier names
    the inner relation and that relation has the column or, unqualified, it
    resolves in the inner schema: the inner relation shadows the outer ones,
    as in DuckDB v1.5.3, which binds a column in the innermost scope where it
    resolves. Otherwise it is an outer reference: recorded in `outer_refs` and
    emitted as a col_ref that the optimizer's `flatten_dependent_joins` hoists
    into the SEMI / ANTI join keys (it is never resolved against the inner
    scan). A QUALIFIED outer reference is resolved in `outer`'s FROM scope
    (`BindScope.resolve_qualified`), so `u.k` over `FROM t, u` is the outer
    output column `k_right`, and an unknown, hidden or ambiguous qualifier is
    refused as a select item's would be; an unqualified one keeps its bare
    name and is not checked here. Self-recursive only (it never calls
    `_bind_select`), so it adds no binder call cycle."""
    if sx.tag == SX_COLUMN:
        if sx.qualifier != "":
            var inner_named = _alias_in(inner_aliases, sx.qualifier)
            if inner_named and _schema_has_col(inner_schema, sx.text):
                return Expr.col_ref(sx.text)
            if inner_named and not outer.scope.answers_to(sx.qualifier):
                raise Error("SQL bind error: unknown column '" + sx.text + "' in correlated subquery")
            if not outer.known:
                raise Error(
                    "SQL not supported: a qualified outer reference `" + sx.qualifier
                    + "." + sx.text + "` in a subquery that is not an AND / OR /"
                    + " NOT / comparison operand of a WHERE clause"
                )
            var oname = outer.scope.resolve_qualified(sx.qualifier, sx.text)
            outer_refs.append(oname)
            return Expr.left(oname)
        if _schema_has_col(inner_schema, sx.text):
            return Expr.col_ref(sx.text)
        # An unqualified OUTER reference keeps its bare name. Every outer
        # reference (this one and the qualified one above) is marked with the
        # COL_SIDE_LEFT qualifier so the
        # optimizer's `flatten_dependent_joins` can tell it apart from an inner
        # column that shares its NAME (a self-correlated subquery — TPC-H Q21's
        # `l3.l_suppkey <> l1.l_suppkey`, where both refs are `l_suppkey`).
        # The flatten pass HOISTS every conjunct carrying a COL_SIDE_LEFT ref
        # out of the inner residual (EQ correlations become equi-keys, non-equi
        # correlations become the join residual); it is never resolved against
        # the inner scan.
        outer_refs.append(String(sx.text))
        return Expr.left(sx.text)
    if sx.tag == SX_INT:
        if _sx_is_big_int(sx):
            raise Error(_big_int_literal_refusal(sx))
        return Expr.literal(ScalarValue.from_int64(sx.int_val))
    if sx.tag == SX_FLOAT:
        return Expr.literal(ScalarValue.from_float(sx.float_val))
    if sx.tag == SX_STRING:
        return Expr.literal(ScalarValue.from_string(String(sx.text)))
    if sx.tag == SX_DATE:
        return Expr.literal(ScalarValue.date32(_date_to_days(sx.text)))
    if sx.tag == SX_TIMESTAMP:
        return Expr.literal(
            ScalarValue.timestamp_micros(
                _timestamp_literal_micros(String(sx.text), sx.op == TSLIT_AWARE)
            )
        )
    if sx.tag == SX_NULL:
        raise Error(_BARE_NULL_REFUSAL)
    if sx.tag == SX_INTERVAL:
        raise Error(INTERVAL_STANDALONE_REFUSAL)
    var null_safe = _lower_null_safe(sx)
    if null_safe:
        return _bind_corr_scalar(null_safe.take(), inner_schema, inner_aliases, outer, outer_refs, catalog, cte_scope, prebound)
    if sx.tag == SX_BINARY:
        var ivl_side = interval_operand_side(sx)
        if ivl_side == 2:
            return interval_date_fold(sx, _bind_corr_scalar(sx._binary.value().left[], inner_schema, inner_aliases, outer, outer_refs, catalog, cte_scope, prebound), inner_schema)
        if ivl_side == 1:
            return interval_date_fold(sx, _bind_corr_scalar(sx._binary.value().right[], inner_schema, inner_aliases, outer, outer_refs, catalog, cte_scope, prebound), inner_schema)
        if _is_null_comparison(sx):
            if sx._binary.value().left[].tag != SX_NULL:
                return _null_comparison(sx.op, _bind_corr_scalar(sx._binary.value().left[], inner_schema, inner_aliases, outer, outer_refs, catalog, cte_scope, prebound))
            if sx._binary.value().right[].tag != SX_NULL:
                return _null_comparison(sx.op, _bind_corr_scalar(sx._binary.value().right[], inner_schema, inner_aliases, outer, outer_refs, catalog, cte_scope, prebound))
            raise Error(_BARE_NULL_REFUSAL)
        var concat_nulls = _concat_null_operands(sx)
        if concat_nulls != 0:
            var cl = _string_null_operand() if (concat_nulls & CONCAT_NULL_LEFT) != 0 else _bind_corr_scalar(sx._binary.value().left[], inner_schema, inner_aliases, outer, outer_refs, catalog, cte_scope, prebound)
            var cr = _string_null_operand() if (concat_nulls & CONCAT_NULL_RIGHT) != 0 else _bind_corr_scalar(sx._binary.value().right[], inner_schema, inner_aliases, outer, outer_refs, catalog, cte_scope, prebound)
            return _bind_sql_operator(sx.op, cl^, cr^, inner_schema)
        var big_cmp = _big_int_cmp_serves(sx)
        var lhs = _bind_big_int_uint64(sx._binary.value().left[]) if (
            big_cmp and _sx_is_big_int(sx._binary.value().left[])
        ) else _bind_corr_scalar(sx._binary.value().left[], inner_schema, inner_aliases, outer, outer_refs, catalog, cte_scope, prebound)
        var rhs = _bind_big_int_uint64(sx._binary.value().right[]) if (
            big_cmp and _sx_is_big_int(sx._binary.value().right[])
        ) else _bind_corr_scalar(sx._binary.value().right[], inner_schema, inner_aliases, outer, outer_refs, catalog, cte_scope, prebound)
        # An OUTER reference types as unknown against `inner_schema`, so `/`
        # falls back to the untyped door's own rule.
        return _bind_sql_operator(sx.op, lhs^, rhs^, inner_schema)
    if sx.tag == SX_BOOL:
        return Expr.literal(ScalarValue.from_bool(sx.int_val != Int64(0)))
    if sx.tag == SX_UNARY:
        return _bind_sql_unary(
            sx.op,
            _bind_corr_scalar(sx._agg.value().arg[], inner_schema, inner_aliases, outer, outer_refs, catalog, cte_scope, prebound),
            inner_schema,
        )
    if sx.tag == SX_LIKE:
        var child = _bind_corr_scalar(sx._agg.value().arg[], inner_schema, inner_aliases, outer, outer_refs, catalog, cte_scope, prebound)
        return _bind_like(sx, child^)
    if sx.tag == SX_CALL:
        # Inside a correlated-subquery predicate the only supported call is the
        # constant-folded `date_diff` (there is no BindScope here to bind call
        # arguments against). The name is looked up in the function table, so
        # every alias of the row reaches this arm.
        var cs_spec = sql_scalar_fn_spec(sx.text)
        if cs_spec.kind == FNK_DESUGAR and cs_spec.op == DSG_DATE_DIFF:
            # This arm folds only `date_diff('day', DATE, DATE)`; the other
            # units are lowered by `plan_expr.temporal_delta` from the
            # BindScope this binder does not have, so they are refused here.
            ref cs_args = sx._call.value().args
            if len(cs_args) == 3 and (
                cs_args[0].tag != SX_STRING or cs_args[0].text.lower() != "day"
            ):
                raise Error(
                    "SQL not supported: only date_diff('day', ...) is supported"
                    + " (got unit that is not the constant 'day')"
                )
            return Expr.literal(ScalarValue.from_int64(_date_diff_days(sx)))
        raise Error(
            "SQL not supported: scalar function '" + sx.text
            + "' inside a correlated subquery predicate"
        )
    if sx.tag == SX_SUBQUERY:
        var idx = sx.subquery_index()
        if idx < 0 or idx >= len(prebound):
            raise Error("SQL bind error: dangling subquery index in correlated subquery")
        return prebound[idx].copy()
    if sx.tag == SX_AGG:
        raise Error("SQL not supported: aggregate inside a correlated subquery predicate")
    if sx.tag == SX_STAR:
        raise Error("SQL bind error: '*' not allowed in a correlated subquery predicate")
    raise Error("SQL bind error: unsupported expression in correlated subquery")


def _single_projected_column(body: SelectStmt) raises -> String:
    """The single column an `IN`-subquery projects (its `in_rhs_col`). The
    subquery must SELECT exactly one bare column."""
    if len(body.select_items) != 1:
        raise Error("SQL bind error: an IN subquery must project exactly one column")
    ref it = body.select_items[0]
    if it.is_star or it.expr.tag != SX_COLUMN:
        raise Error("SQL bind error: an IN subquery must project a single bare column")
    return String(it.expr.text)


def _bind_correlated_subquery_body(
    body: SelectStmt,
    kind: UInt8,
    in_lhs_col: String,
    catalog: SqlCatalog,
    cte_scope: CteScope,
    prebound: List[Expr],
    outer: _CorrOuter,
    lhs_null_free: Bool = False,
) raises -> Expr:
    """Bind one parked predicate-subquery body (EXISTS / NOT EXISTS / IN /
    NOT IN) -> a correlated-subquery `Expr` (CORR_KIND_EXISTS -> SEMI /
    CORR_KIND_NOT_EXISTS -> ANTI). Called only from `_bind_query`'s pre-bind
    loop, never from `_bind_scalar` (that back-edge would make `_bind_scalar`
    and `_bind_select` mutually recursive). Builds the inner plan directly
    (not via `_bind_select`) so the inner WHERE binds qualifier-aware,
    splitting inner from outer columns; `_bind_select` would reject the outer
    refs. The exception is the uncorrelated IN body below, which
    `_bind_uncorrelated_in_body` binds with `_bind_select`.

    IN is unified onto EXISTS by synthesizing the membership equi
    `inner_projected_col = in_lhs_col` and folding it into the inner WHERE
    (`x IN (SELECT y FROM t WHERE p)` == `EXISTS (SELECT 1 FROM t WHERE p AND
    y = x)`); the optimizer's `flatten_dependent_joins` then hoists that equi
    into the semi join key. NOT IN is not that ANTI join alone: it is
    NULL-aware, and `_bind_null_aware_not_in` builds it.

    An IN / NOT IN body outside the shape below (a join, GROUP BY / HAVING,
    DISTINCT, ORDER BY / LIMIT / OFFSET, a projection that is not one bare
    column) is bound whole by `_bind_uncorrelated_in_body`, which serves it
    uncorrelated only. For EXISTS and the IN shape below: a single-table inner
    FROM; no GROUP BY / HAVING / ORDER BY / LIMIT / OFFSET / DISTINCT in the
    subquery body. Anything else raises."""
    if (kind == SUBQ_IN or kind == SUBQ_NOT_IN) and _in_body_is_general(body):
        return _bind_uncorrelated_in_body(
            body, kind, in_lhs_col, catalog, cte_scope, prebound, lhs_null_free
        )
    if len(body.from_tables) != 1:
        raise Error("SQL not supported: a predicate subquery must have a single-table FROM")
    # `body.offset` is refused with `body.limit`: without it,
    # `x IN (SELECT y FROM t OFFSET 3)` would bind with the offset dropped.
    if (
        len(body.group_by) > 0 or body.having_pred or len(body.order_by) > 0
        or body.limit or body.offset or body.distinct
    ):
        raise Error("SQL not supported: GROUP BY / HAVING / ORDER BY / LIMIT / OFFSET / DISTINCT inside a predicate subquery")
    if len(body.distinct_on) > 0 or body.qualify_pred:
        raise Error("SQL not supported: DISTINCT ON / QUALIFY inside an EXISTS subquery")

    if kind == SUBQ_NOT_IN:
        return _bind_null_aware_not_in(
            body, in_lhs_col, catalog, cte_scope, prebound, outer, lhs_null_free
        )

    ref rel = body.from_tables[0]
    var inner_schema = _relation_schema(rel, catalog, cte_scope)
    var inner_aliases = _visible_qualifiers(rel)
    var scan = _relation_scan(rel, catalog, cte_scope)

    var outer_refs = List[String]()
    var where_expr: Optional[Expr] = None
    if body.where_pred:
        where_expr = _bind_corr_scalar(
            body.where_pred.value(), inner_schema, inner_aliases, outer, outer_refs, catalog, cte_scope, prebound
        )

    # IN / NOT IN: synthesize the membership equi `inner_proj = in_lhs_col`.
    # `in_lhs_col` is an OUTER column (the LHS of `x IN (...)`), so mark it
    # COL_SIDE_LEFT (consistent with `_bind_corr_scalar`'s outer refs) — the
    # flatten pass lifts this equi into the semi/anti join key.
    if kind == SUBQ_IN or kind == SUBQ_NOT_IN:
        var proj_col = _single_projected_column(body)
        var equi = Expr.binary(BIN_EQ, Expr.col_ref(proj_col), Expr.left(in_lhs_col))
        outer_refs.append(String(in_lhs_col))
        if where_expr:
            where_expr = Optional(Expr.binary(BIN_AND, where_expr.take(), equi^))
        else:
            where_expr = Optional(equi^)

    var inner_plan: LogicalPlan
    if where_expr:
        inner_plan = LogicalPlan.filter(where_expr.take(), scan^)
    else:
        inner_plan = scan^

    var uniq_refs = _dedup_names(outer_refs)
    var corr_kind: UInt8
    if kind == SUBQ_EXISTS or kind == SUBQ_IN:
        corr_kind = CORR_KIND_EXISTS
    else:
        corr_kind = CORR_KIND_NOT_EXISTS
    return Expr.correlated_subquery(inner_plan^, uniq_refs^, corr_kind)


# =============================================================================
# IN / NOT IN over a body bound whole
# =============================================================================


# The name the single column of a whole-bound IN body is projected under, so
# the membership equi and the NOT IN counts name it the same way whatever the
# body's own output name is (`u.k - 2`, `max(v)`).
comptime IN_BODY_COLUMN = "__in_y"


def _in_body_is_general(body: SelectStmt) -> Bool:
    """True when an IN / NOT IN body is not the one-table, one-bare-column,
    WHERE-only shape `_bind_correlated_subquery_body` binds inner and outer
    columns apart in: it has more than one FROM relation or a JOIN, a GROUP
    BY, HAVING, DISTINCT [ON], QUALIFY, ORDER BY, LIMIT or OFFSET, or does not
    project exactly one bare column."""
    if len(body.from_tables) != 1 or len(body.joins) > 0:
        return True
    if (
        len(body.group_by) > 0 or body.having_pred or len(body.order_by) > 0
        or body.limit or body.offset or body.distinct
        or len(body.distinct_on) > 0 or Bool(body.qualify_pred)
    ):
        return True
    if len(body.select_items) != 1:
        return True
    ref it = body.select_items[0]
    return it.is_star or it.expr.tag != SX_COLUMN


def _bind_uncorrelated_in_body(
    body: SelectStmt,
    kind: UInt8,
    in_lhs_col: String,
    catalog: SqlCatalog,
    cte_scope: CteScope,
    prebound: List[Expr],
    lhs_null_free: Bool,
) raises -> Expr:
    """`x [NOT] IN (<body>)` for a body `_in_body_is_general` names: the body
    is bound whole (`_bind_select`), as a derived table would be, and its one
    column projected as `IN_BODY_COLUMN` (y). The body is uncorrelated: it
    binds against its own FROM only, so a column of the outer query in it is
    the binder's unknown-column error.

    IN is `EXISTS (body WHERE y = x)`, the SEMI join. NOT IN is that ANTI join
    with the two query-wide facts of the uncorrelated NOT IN lowering (see the
    NULL-aware section below): no y is NULL, and x is not NULL or the body is
    empty. No parquet null count describes a whole-bound body, so the y check
    always runs; the x check is left out when `lhs_null_free` proves x."""
    var inner = _bind_select(body, catalog, cte_scope, prebound)
    if inner.output_schema.num_columns() != 1:
        raise Error("SQL bind error: an IN subquery must project exactly one column")
    var proj = ExprArray()
    proj.append(
        Expr.alias(Expr.col_ref(inner.output_schema.field_name(0)), String(IN_BODY_COLUMN))
    )
    var body_plan = LogicalPlan.project(proj^, inner^)
    var member = LogicalPlan.filter(
        Expr.binary(BIN_EQ, Expr.col_ref(String(IN_BODY_COLUMN)), Expr.left(in_lhs_col)),
        body_plan.copy(),
    )
    var refs = List[String]()
    refs.append(String(in_lhs_col))
    if kind == SUBQ_IN:
        return Expr.correlated_subquery(member^, refs^, CORR_KIND_EXISTS)
    var anti = Expr.correlated_subquery(member^, refs^, CORR_KIND_NOT_EXISTS)
    var no_null_y = Expr.binary(
        BIN_EQ,
        _null_count_scalar(body_plan.copy(), String(IN_BODY_COLUMN)),
        Expr.literal(ScalarValue.from_int64(0)),
    )
    if lhs_null_free:
        return Expr.binary(BIN_AND, anti^, no_null_y^)
    var s_empty = Expr.binary(
        BIN_EQ,
        _count_star_scalar(body_plan^, String("__not_in_rows")),
        Expr.literal(ScalarValue.from_int64(0)),
    )
    var lhs_ok = Expr.binary(
        BIN_OR, Expr.unary(UN_IS_NOT_NULL, Expr.col_ref(in_lhs_col)), s_empty^
    )
    return Expr.binary(BIN_AND, anti^, Expr.binary(BIN_AND, no_null_y^, lhs_ok^))


# =============================================================================
# `x NOT IN (SELECT y ...)` is NULL-aware
# =============================================================================
#
# DuckDB v1.5.3, L(lk) = [1, 2, 4, NULL], R(rk) = [2, 3, NULL], N(nk) = [2, 3]:
#
#   lk NOT IN (SELECT rk FROM R)                        []           (a NULL rk)
#   lk NOT IN (SELECT rk FROM R WHERE rk IS NOT NULL)   [1, 4]       (NULL lk dropped)
#   lk NOT IN (SELECT nk FROM N)                        [1, 4]
#   lk NOT IN (SELECT rk FROM R WHERE rk > 100)         [1, 2, 4, NULL]  (empty: all)
#
# The bare ANTI join of `NOT EXISTS (... y = x)` would answer [1, 4, NULL] for
# the first three. Three-valued logic, stated per outer row:
#
#   x NOT IN S  is  TRUE   when S is empty, or x is not NULL and no y = x and
#                          no y is NULL;
#               is  FALSE  when some y = x;
#               is  NULL   otherwise, and a WHERE keeps only TRUE.
#
# => keep  <=>  NOT EXISTS (S: y = x)  and  S has no NULL y  and
#              (x IS NOT NULL or S is empty)
#
# Two lowerings of "S has no NULL y" / "S is empty":
#
#   Uncorrelated S: the two facts are constants for the query, so they are two
#     global-aggregate scalar subqueries compared with 0: `count(*) - count(y)`
#     (the NULL ys) and `count(*)` (the rows). An uncorrelated
#     `NOT EXISTS (SELECT 1 FROM R WHERE rk IS NULL)` would be a join with no
#     equi key.
#   Correlated S (its WHERE names an outer column): the facts vary per outer
#     row, so they are two more NOT EXISTS over the same correlated body
#     (`S AND y IS NULL` and `S AND x IS NULL`), each an ANTI join keyed on the
#     body's own equi correlation. A body correlated only by a non-equi
#     predicate (`R.rv > L.lv`) has no key for those two joins and is refused
#     by name (`_NOT_IN_NON_EQUI_REFUSAL`).
#
# When the facts are known before binding (`_rel_col_null_free`: the parquet
# null counts say y, or x, holds no NULL), the matching check is left out.
#
# `x` is the name `_in_lhs_output_name` gives the LHS column, the same name
# the membership equi uses.


def _not_in_inner_plan(
    body: SelectStmt,
    var extra: Optional[Expr],
    mut outer_refs: List[String],
    catalog: SqlCatalog,
    cte_scope: CteScope,
    prebound: List[Expr],
    outer: _CorrOuter,
) raises -> LogicalPlan:
    """A FRESH `Filter(body.where AND extra, scan(body.from))` for one of the
    NOT IN lowering's sub-plans. Each call binds its own copy — plan nodes are
    move-only — and appends the body's outer references to `outer_refs`."""
    ref rel = body.from_tables[0]
    var inner_schema = _relation_schema(rel, catalog, cte_scope)
    var inner_aliases = _visible_qualifiers(rel)
    var scan = _relation_scan(rel, catalog, cte_scope)
    var where_expr: Optional[Expr] = None
    if body.where_pred:
        where_expr = _bind_corr_scalar(
            body.where_pred.value(), inner_schema, inner_aliases, outer, outer_refs, catalog, cte_scope, prebound
        )
    if extra:
        if where_expr:
            where_expr = Optional(Expr.binary(BIN_AND, where_expr.take(), extra.take()))
        else:
            where_expr = Optional(extra.take())
    if where_expr:
        return LogicalPlan.filter(where_expr.take(), scan^)
    return scan^


comptime _NOT_IN_NON_EQUI_REFUSAL = (
    "SQL not supported: `x NOT IN (SELECT y ...)` whose subquery is correlated"
    " only by a NON-EQUALITY predicate (e.g. `R.rv > L.lv`). NOT IN is"
    " NULL-aware - a NULL y, or a NULL x, changes the answer for that outer row"
    " - and this engine checks both per row with anti joins keyed on an"
    " EQUALITY correlation (`R.a = L.b`), which this subquery does not have."
    " Add one, or - if neither column can hold a NULL - write"
    " `NOT EXISTS (SELECT 1 FROM ... WHERE ... AND y = x)`, which is the same"
    " query exactly when there are no NULLs (NOT EXISTS is not NULL-aware)."
)


def _rel_col_null_free(
    rel: FromRelation, col: String, catalog: SqlCatalog, cte_scope: CteScope
) -> Bool:
    """True iff `col` of FROM relation `rel` provably holds no NULL: `rel` is a
    parquet relation (a `read_parquet('path')` TVF or a catalog parquet table,
    not a CTE / derived table) and the null count recorded before binding
    (`cte_scope.parquet`) is 0 for the column in every one of its files (a
    `read_parquet` relation's resolved files, a catalog table's paths). A Hive
    partition column is in no file, has no recorded count, and so answers
    False. Anything else (no recorded count, a glob, another source kind, an error)
    answers False, which only costs the NOT IN lowering its run-time NULL
    checks, never a wrong answer.

    A file-level fact: a row subset of the file (the subquery's own WHERE)
    holds no NULL if the file holds none."""
    var paths = List[String]()
    try:
        if rel.tvf_path:
            if not is_parquet_tvf_kind(rel.tvf_kind):
                return False
            var src = cte_scope.parquet.source_of(
                rel.tvf_path.value(), rel.tvf_opts.hive_partitioning
            )
            for i in range(len(src.paths)):
                paths.append(String(src.paths[i]))
        else:
            if cte_scope.find(rel.name) >= 0 or not catalog.has(rel.name):
                return False
            var t = catalog.table_of(rel.name)
            if t.source.tag != SOURCE_VARIANT_PARQUET:
                return False
            ref ps = t.source._parquet.value()
            for i in range(len(ps.paths)):
                paths.append(String(ps.paths[i]))
        if len(paths) == 0:
            return False
        var schema = _relation_schema(rel, catalog, cte_scope)
        var file_col = String("")
        for i in range(schema.num_columns()):
            if schema.field_name(i).lower() == col.lower():
                file_col = String(schema.field_name(i))
        if file_col.byte_length() == 0:
            return False
        for i in range(len(paths)):
            if path_has_glob(paths[i]):
                return False
            var nc = cte_scope.parquet.null_count(paths[i], file_col)
            if not nc or nc.value() != 0:
                return False
        return True
    except:
        return False


def _where_top_conjunct_is_subquery(e: SqlExpr, idx: Int) -> Bool:
    """`e`'s AND chain carries `SX_SUBQUERY(idx)` as a TOP-LEVEL conjunct."""
    if e.tag == SX_SUBQUERY:
        return e.subquery_index() == idx
    if e.tag == SX_BINARY and e.op == SXOP_AND:
        return _where_top_conjunct_is_subquery(
            e._binary.value().left[], idx
        ) or _where_top_conjunct_is_subquery(e._binary.value().right[], idx)
    return False


def _sx_contains_subquery(e: SqlExpr, idx: Int) -> Bool:
    """`e` holds `SX_SUBQUERY(idx)` under its SX_BINARY (AND / OR / comparison)
    and SX_UNARY (NOT / IS NULL) nodes. Other node kinds are not searched."""
    if e.tag == SX_SUBQUERY:
        return e.subquery_index() == idx
    if e.tag == SX_BINARY:
        return _sx_contains_subquery(
            e._binary.value().left[], idx
        ) or _sx_contains_subquery(e._binary.value().right[], idx)
    if e.tag == SX_UNARY:
        return _sx_contains_subquery(e._agg.value().arg[], idx)
    return False


def _where_holds_subquery(s: SelectStmt, idx: Int) -> Bool:
    """`s` has a WHERE and `_sx_contains_subquery` finds subquery `idx` in it."""
    if not s.where_pred:
        return False
    return _sx_contains_subquery(s.where_pred.value(), idx)


def _in_lhs_output_name(stmt: SelectStmt, idx: Int, outer: _CorrOuter) raises -> String:
    """The name the membership equi of `[NOT] IN (subquery)` `idx` binds its
    left column by (and the name `_not_in_lhs_is_null_free` proves).

    An unqualified `x` keeps its bare name, as the rest of a WHERE binds it.
    A qualified `q.x` resolves (`BindScope.resolve_qualified`) in `outer`,
    the FROM scope of the statement whose WHERE holds the subquery
    (`_corr_outer_of`): the top statement or another subquery's body (a
    derived table, a UNION ALL branch, a subquery predicate). Over
    `FROM t, u`, `u.k` is the output column `k_right`. (A CTE body is bound
    before this runs and refuses a subquery it holds.) A qualified left
    column found in no WHERE that way (one in a HAVING, a select item or an
    outer join's ON, or under a CASE or a function call) is refused."""
    ref sd = stmt.subqueries[idx]
    if sd.in_lhs_qualifier == "":
        return String(sd.in_lhs_col)
    if outer.known:
        return outer.scope.resolve_qualified(sd.in_lhs_qualifier, sd.in_lhs_col)
    raise Error(
        "SQL not supported: a qualified left column `" + sd.in_lhs_qualifier
        + "." + sd.in_lhs_col + "` of `IN (subquery)` that is not an AND / OR /"
        + " NOT / comparison operand of a WHERE clause"
    )


def _not_in_lhs_is_null_free(
    stmt: SelectStmt, idx: Int, col: String, catalog: SqlCatalog, cte_scope: CteScope
) -> Bool:
    """`_bind_query`'s proof that the LHS column of NOT IN subquery `idx` holds no
    NULL in the rows the WHERE sees. Only when the proof is airtight:

      * the NOT IN is a TOP-LEVEL conjunct of the statement's OWN WHERE (so its
        outer relation is `stmt.from_tables`, not a CTE / derived / nested body);
      * no OUTER join in that FROM (a null-extended side manufactures NULLs no
        file statistic records);
      * exactly ONE relation of the statement's FROM scope (`_build_bind_scope`,
        the scope the outer WHERE binds against) has an OUTPUT column named
        `col`, and that relation's SOURCE column (`k` for a join-renamed
        `k_right`) passes `_rel_col_null_free`. A relation a SEMI / ANTI join
        adds is not in that scope: its columns are not in the WHERE's input."""
    if not stmt.where_pred:
        return False
    if not _where_top_conjunct_is_subquery(stmt.where_pred.value(), idx):
        return False
    for i in range(len(stmt.joins)):
        var k = stmt.joins[i].kind
        if k == JK_LEFT or k == JK_RIGHT or k == JK_FULL:
            return False
    var owner = -1
    var src_col = String("")
    try:
        var scope = _build_bind_scope(stmt.from_tables, stmt.joins, catalog, cte_scope)
        for ri in range(len(scope.rels)):
            ref r = scope.rels[ri]
            for c in range(len(r.out)):
                if r.out[c].lower() == col.lower():
                    if owner >= 0:
                        return False
                    owner = r.rel_idx
                    src_col = String(r.orig[c])
    except:
        return False
    if owner < 0:
        return False
    return _rel_col_null_free(stmt.from_tables[owner], src_col, catalog, cte_scope)


def _expr_is_equi_correlation(e: Expr) -> Bool:
    """`e` is `<inner col> = <outer col>` (either order) — the conjunct shape
    `flatten_dependent_joins` lifts into a join KEY."""
    if e.tag != EXPR_BINARY_OP or e.binary_op() != BIN_EQ:
        return False
    ref l = e.binary_left_ref()
    ref r = e.binary_right_ref()
    if l.tag != EXPR_COL_REF or r.tag != EXPR_COL_REF:
        return False
    var ls = l.col_ref_side()
    var rs = r.col_ref_side()
    return (ls == COL_SIDE_LEFT) != (rs == COL_SIDE_LEFT)


def _conjuncts_have_equi_correlation(e: Expr) -> Bool:
    if e.tag == EXPR_BINARY_OP and e.binary_op() == BIN_AND:
        return _conjuncts_have_equi_correlation(
            e.binary_left_ref()
        ) or _conjuncts_have_equi_correlation(e.binary_right_ref())
    return _expr_is_equi_correlation(e)


def _body_has_equi_correlation(
    body: SelectStmt,
    catalog: SqlCatalog,
    cte_scope: CteScope,
    prebound: List[Expr],
    outer: _CorrOuter,
) raises -> Bool:
    """Does the subquery's own WHERE carry a top-level `inner = outer` conjunct?"""
    if not body.where_pred:
        return False
    ref rel = body.from_tables[0]
    var inner_schema = _relation_schema(rel, catalog, cte_scope)
    var inner_aliases = _visible_qualifiers(rel)
    var refs = List[String]()
    var w = _bind_corr_scalar(
        body.where_pred.value(), inner_schema, inner_aliases, outer, refs, catalog, cte_scope, prebound
    )
    return _conjuncts_have_equi_correlation(w)


def _count_star_scalar(var inner: LogicalPlan, out_name: String) -> Expr:
    """`(SELECT count(*) FROM <inner>)` as an UNCORRELATED scalar subquery — a
    global aggregate, so `scalar_subquery_decorrelate` proves it one row."""
    var aggs = AggExprArray()
    var none_arg: Optional[Expr] = None
    aggs.append(AggExpr(AGG_COUNT, none_arg^, Optional[String](String(out_name))))
    var agg_plan = LogicalPlan.aggregate(ExprArray(), aggs^, inner^)
    var no_refs = List[String]()
    return Expr.correlated_subquery(agg_plan^, no_refs^, CORR_KIND_SCALAR)


def _null_count_scalar(var inner: LogicalPlan, col: String) -> Expr:
    """`(SELECT count(*) - count(col) FROM <inner>)` — the number of NULLs in
    `col` — as an UNCORRELATED scalar subquery.

    Counted, not filtered: the difference of two counts over one scan states
    the fact with no extra predicate on the subquery's input."""
    var aggs = AggExprArray()
    var none_arg: Optional[Expr] = None
    aggs.append(AggExpr(AGG_COUNT, none_arg^, Optional[String](String("__not_in_rows"))))
    aggs.append(AggExpr(AGG_COUNT, Optional(Expr.col_ref(col)), Optional[String](String("__not_in_ys"))))
    var agg_plan = LogicalPlan.aggregate(ExprArray(), aggs^, inner^)
    var diff = ExprArray()
    diff.append(
        Expr.alias(
            Expr.binary(BIN_SUB, Expr.col_ref("__not_in_rows"), Expr.col_ref("__not_in_ys")),
            String("__not_in_null_rows"),
        )
    )
    var proj = LogicalPlan.project(diff^, agg_plan^)
    var no_refs = List[String]()
    return Expr.correlated_subquery(proj^, no_refs^, CORR_KIND_SCALAR)


def _bind_null_aware_not_in(
    body: SelectStmt,
    in_lhs_col: String,
    catalog: SqlCatalog,
    cte_scope: CteScope,
    prebound: List[Expr],
    outer: _CorrOuter,
    lhs_null_free: Bool,
) raises -> Expr:
    """`x NOT IN (SELECT y FROM r [WHERE p])` -> DuckDB's three-valued answer as
    a WHERE conjunct. See the section header for the rule and the two
    lowerings. `lhs_null_free` is `_bind_query`'s proof that x holds no NULL
    (see `_not_in_lhs_is_null_free`); y's proof is taken here."""
    var proj_col = _single_projected_column(body)
    # A fact the parquet null counts already prove is not checked at run time:
    # each check adds joins to the plan, not just a scan.
    var y_null_free = _rel_col_null_free(
        body.from_tables[0], proj_col, catalog, cte_scope
    )

    # (1) The membership ANTI join.
    var member_refs = List[String]()
    var member = _not_in_inner_plan(
        body,
        Optional(Expr.binary(BIN_EQ, Expr.col_ref(proj_col), Expr.left(in_lhs_col))),
        member_refs, catalog, cte_scope, prebound, outer,
    )
    # `_bind_corr_scalar` appended the BODY's outer references only (the
    # synthesized equi is built here, not bound), so this is the correlation
    # test.
    var correlated = len(member_refs) > 0
    member_refs.append(String(in_lhs_col))
    var anti = Expr.correlated_subquery(
        member^, _dedup_names(member_refs), CORR_KIND_NOT_EXISTS
    )

    if y_null_free and lhs_null_free:
        # No NULL on either side: NOT IN IS the anti join, exactly.
        return anti^

    if correlated:
        # (2) and (3) are ANTI joins with NO membership equi of their own, so
        # their only key is the body's own EQUALITY correlation. Without one
        # the engine refuses them at execution with its join-envelope text;
        # refuse BY NAME here instead, where the reason can be said.
        if not _body_has_equi_correlation(body, catalog, cte_scope, prebound, outer):
            raise Error(_NOT_IN_NON_EQUI_REFUSAL)
        # (2) no NULL y in S(row):  NOT EXISTS (S AND y IS NULL)
        var null_refs = List[String]()
        var null_rows = _not_in_inner_plan(
            body, Optional(Expr.unary(UN_IS_NULL, Expr.col_ref(proj_col))),
            null_refs, catalog, cte_scope, prebound, outer,
        )
        var no_null_y = Expr.correlated_subquery(
            null_rows^, _dedup_names(null_refs), CORR_KIND_NOT_EXISTS
        )
        # (3) x IS NOT NULL or S(row) is empty:  NOT EXISTS (S AND x IS NULL)
        var lhs_refs = List[String]()
        var lhs_null = _not_in_inner_plan(
            body, Optional(Expr.unary(UN_IS_NULL, Expr.left(in_lhs_col))),
            lhs_refs, catalog, cte_scope, prebound, outer,
        )
        lhs_refs.append(String(in_lhs_col))
        var lhs_ok = Expr.correlated_subquery(
            lhs_null^, _dedup_names(lhs_refs), CORR_KIND_NOT_EXISTS
        )
        if y_null_free:
            _ = no_null_y^
            return Expr.binary(BIN_AND, anti^, lhs_ok^)
        if lhs_null_free:
            _ = lhs_ok^
            return Expr.binary(BIN_AND, anti^, no_null_y^)
        return Expr.binary(
            BIN_AND, anti^, Expr.binary(BIN_AND, no_null_y^, lhs_ok^)
        )

    # UNCORRELATED: the two facts are query-wide constants.
    var r_null = List[String]()
    var none_extra: Optional[Expr] = None
    var null_rows = _not_in_inner_plan(
        body, none_extra^, r_null, catalog, cte_scope, prebound, outer,
    )
    var r_all = List[String]()
    var none_extra2: Optional[Expr] = None
    var all_rows = _not_in_inner_plan(
        body, none_extra2^, r_all, catalog, cte_scope, prebound, outer,
    )
    var no_null_y = Expr.binary(
        BIN_EQ,
        _null_count_scalar(null_rows^, proj_col),
        Expr.literal(ScalarValue.from_int64(0)),
    )
    var s_empty = Expr.binary(
        BIN_EQ,
        _count_star_scalar(all_rows^, String("__not_in_rows")),
        Expr.literal(ScalarValue.from_int64(0)),
    )
    var lhs_ok = Expr.binary(
        BIN_OR, Expr.unary(UN_IS_NOT_NULL, Expr.col_ref(in_lhs_col)), s_empty^
    )
    if y_null_free:
        _ = no_null_y^
        return Expr.binary(BIN_AND, anti^, lhs_ok^)
    if lhs_null_free:
        _ = lhs_ok^
        return Expr.binary(BIN_AND, anti^, no_null_y^)
    return Expr.binary(BIN_AND, anti^, Expr.binary(BIN_AND, no_null_y^, lhs_ok^))


