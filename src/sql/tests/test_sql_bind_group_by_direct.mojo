# =============================================================================
# Direct tests of GROUP BY resolution and the grouped SELECT list
# (sql_bind_aggregate)
# =============================================================================
#
# Each query is parsed and bound by a small local pipeline (scan, WHERE, the
# aggregate binder, ORDER BY, LIMIT) over one table or a cross join; the test
# compares the plan text or the binder's message.
#   1. A GROUP BY item is an ordinal, a SELECT alias or an expression; an
#      input column wins over an alias of the same name, an ordinal is range
#      checked and a literal past BIGINT is refused.
#   2. A computed key is materialised by a Project below the aggregate, and a
#      repeated key is one key.
#   3. A literal constant key is elided while a non-constant key remains and
#      is kept as a zero-key aggregate otherwise; a SELECT item naming an
#      elided key is re-projected.
#   4. A SELECT item that is neither a key nor an aggregate is answered when
#      every column it reads is a column key (a literal reads none), computed
#      above the aggregate; a bare integer literal there, or one naming an
#      elided constant key, is INT32 for a result list. An item reading a
#      non-key column or a computed key, an aggregate or a window inside
#      GROUP BY, and an unknown key are refused by name. A bare NULL operand
#      of `||` over an aggregate binds as the STRING-typed NULL.
#   5. ORDER BY a group key that is not selected is carried and pruned; an
#      ORDER BY on a non-key column is refused.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from plan_expr.expr import Expr
from plan_ir.logical_plan import ExprArray, JOIN_CROSS, LogicalPlan

from sql.sql_ast import JK_CROSS, SX_COLUMN, SelectStmt
from sql.sql_bind_aggregate import _bind_aggregate, _bind_projection
from sql.sql_bind_expr import _bind_scalar
from sql.sql_bind_parquet import ParquetFacts
from sql.sql_bind_scope import (
    CteScope, _build_bind_scope, _dedupe_join_right, _relation_scan,
)
from sql.sql_bind_window_order import (
    _OK_COLUMN, _OK_OUTPUT, _bind_order, _bind_window_projection,
    _classify_order_keys, _has_window, _order_key_name, _order_output_column,
)
from sql.sql_bind_window_group import _bind_grouped_windows
from sql.sql_catalog import SqlCatalog
from sql.sql_window_keys import _select_is_grouped
from sql.sql_parser import parse_sql
from sql.sql_token import tokenize


def _two(
    mut cat: SqlCatalog,
    name: String,
    c0: String,
    t0: ArrowType,
    c1: String,
    t1: ArrowType,
):
    """Register parquet table `name`(c0 NOT NULL, c1 NULL)."""
    var sb = SchemaBuilder()
    sb.add_field(Field(c0, t0, False))
    sb.add_field(Field(c1, t1, True))
    cat.add_parquet(name, name + ".parquet", sb.build())


def _catalog() raises -> SqlCatalog:
    """t(k, v, s, g, d, ts, i32, dc, b, f32, u64, j), u(k, w, s), kk(k, a),
    mm(k, b), up(K, B), kk2(k, k_right): parquet tables with given schemas
    (no file is opened)."""
    var cat = SqlCatalog()
    var t = SchemaBuilder()
    t.add_field(Field(String("k"), ArrowType.INT64, False))
    t.add_field(Field(String("v"), ArrowType.FLOAT64, True))
    t.add_field(Field(String("s"), ArrowType.STRING, True))
    t.add_field(Field(String("g"), ArrowType.INT64, True))
    t.add_field(Field(String("d"), ArrowType.DATE32, True))
    t.add_field(Field.timestamp(String("ts"), ArrowType.TIMESTAMP_US, String(""), True))
    t.add_field(Field(String("i32"), ArrowType.INT32, True))
    t.add_field(Field.decimal128(String("dc"), 12, 2, True))
    t.add_field(Field(String("b"), ArrowType.BOOL, True))
    t.add_field(Field(String("f32"), ArrowType.FLOAT32, True))
    t.add_field(Field(String("u64"), ArrowType.UINT64, True))
    t.add_field(Field(String("j"), ArrowType.STRING, True))
    cat.add_parquet(String("t"), String("t.parquet"), t.build())
    var u = SchemaBuilder()
    u.add_field(Field(String("k"), ArrowType.INT64, False))
    u.add_field(Field(String("w"), ArrowType.INT64, True))
    u.add_field(Field(String("s"), ArrowType.STRING, True))
    cat.add_parquet(String("u"), String("u.parquet"), u.build())
    _two(cat, "kk", "k", ArrowType.INT64, "a", ArrowType.INT64)
    _two(cat, "mm", "k", ArrowType.INT64, "b", ArrowType.INT64)
    _two(cat, "up", "K", ArrowType.INT64, "B", ArrowType.INT64)
    _two(cat, "kk2", "k", ArrowType.INT64, "k_right", ArrowType.INT64)
    return cat^


def _select(stmt: SelectStmt, cat: SqlCatalog, int32_literals: Bool = False) raises -> LogicalPlan:
    """Bind one single-table SELECT the way the statement binder will: scan,
    WHERE, then the window, aggregate or plain projection, DISTINCT, ORDER BY,
    LIMIT, and the final prune of the columns carried only for the sort. The
    pieces under test are the modules this file imports."""
    if len(stmt.from_tables) == 0:
        raise Error("SQL bind error: FROM clause has no tables")
    var cte = CteScope(ParquetFacts())
    var prebound = List[Expr]()
    var scope = _build_bind_scope(stmt.from_tables, stmt.joins, cat, cte)
    var plan = _relation_scan(stmt.from_tables[0], cat, cte)
    for i in range(1, len(stmt.from_tables)):
        if stmt.joins[i - 1].kind != JK_CROSS or stmt.joins[i - 1].is_keyed():
            raise Error("test harness: cross joins only")
        var right = _relation_scan(stmt.from_tables[i], cat, cte)
        right = _dedupe_join_right(plan.output_schema, right^, List[String]())
        plan = LogicalPlan.join(
            plan^, right^, List[String](), List[String](), JOIN_CROSS
        )
    var schema = scope.out_schema.copy()
    if stmt.where_pred:
        var pred = _bind_scalar(stmt.where_pred.value(), schema, scope, cat, cte, prebound)
        plan = LogicalPlan.filter(pred^, plan^)
    var has_agg = False
    for i in range(len(stmt.select_items)):
        if (not stmt.select_items[i].is_star) and stmt.select_items[i].expr.contains_aggregate():
            has_agg = True
    var grouped = len(stmt.group_by) > 0
    var has_window = _has_window(stmt)
    var order_names = List[String]()
    if not stmt.distinct:
        for i in range(len(stmt.order_by)):
            ref okx = stmt.order_by[i]
            if okx.expr.tag == SX_COLUMN:
                order_names.append(_order_key_name(okx.expr, scope))
    var order_carry = List[String]()
    var order_kind = List[Int]()
    var order_out_idx = List[Int]()
    var order_expr_idx = List[Int]()
    var order_expr_names = List[String]()
    _classify_order_keys(
        stmt, schema, scope, order_kind, order_out_idx, order_expr_idx,
        order_expr_names,
    )
    if has_window:
        if _select_is_grouped(stmt):
            plan = _bind_grouped_windows(
                stmt, schema, scope, plan^, cat, cte, prebound, order_names,
                order_carry, order_expr_idx, order_expr_names,
            )
        else:
            plan = _bind_window_projection(
                stmt, schema, scope, plan^, cat, cte, prebound, order_names,
                order_carry, order_expr_idx, order_expr_names,
            )
    elif has_agg or grouped:
        plan = _bind_aggregate(
            stmt, schema, scope, plan^, cat, cte, prebound, order_names,
            order_carry, order_expr_idx, order_expr_names,
            result_int_literals=int32_literals,
        )
    else:
        plan = _bind_projection(
            stmt, schema, scope, plan^, cat, cte, prebound, order_names,
            order_carry, order_expr_idx, order_expr_names,
        )
    var n_result = plan.output_schema.num_columns() - len(order_carry)
    if stmt.distinct:
        var all_cols: Optional[List[String]] = None
        plan = LogicalPlan.distinct(all_cols^, plan^)
    if len(stmt.order_by) > 0:
        var sort_names = List[String]()
        for i in range(len(stmt.order_by)):
            if order_kind[i] == _OK_COLUMN:
                sort_names.append(_order_key_name(stmt.order_by[i].expr, scope))
            elif order_kind[i] == _OK_OUTPUT:
                sort_names.append(
                    _order_output_column(plan.output_schema, order_out_idx[i], n_result)
                )
            else:
                sort_names.append(String("__order_key_") + String(i))
        plan = _bind_order(stmt, plan^, scope, sort_names)
    var offset = 0
    if stmt.offset:
        offset = stmt.offset.value()
    if stmt.limit:
        plan = LogicalPlan.limit(stmt.limit.value(), plan^, offset=offset)
    elif offset > 0:
        raise Error(
            "SQL not supported: OFFSET without LIMIT — this dialect honours an"
            " OFFSET only as part of a row window, so write"
            " `LIMIT <n> OFFSET " + String(offset) + "` with an explicit"
            " row count. (Refused rather than ignored: silently dropping the"
            " OFFSET would return every row.)"
        )
    if len(order_carry) > 0:
        var keep = plan.output_schema.num_columns() - len(order_carry)
        var prune = ExprArray()
        for c in range(keep):
            prune.append(Expr.col_ref(plan.output_schema.field_name(c)))
        plan = LogicalPlan.project(prune^, plan^)
    return plan^


def _got(sql: String, int32_literals: Bool = False) raises -> String:
    """The bound plan's text, or `ERR: ` and the binder's message.
    `int32_literals` binds the list as a query's result list is bound."""
    var cat = _catalog()
    try:
        var st = parse_sql(tokenize(sql))
        return String(_select(st.query, cat, int32_literals))
    except e:
        return String("ERR: ") + String(e)


def _got_expr(expr: String) raises -> String:
    """The text of `expr` as the plain projection `SELECT <expr> AS x FROM t`
    binds it: the same `_bind_scalar` over the same columns, so a grouped item
    over the keys is expected to print the same."""
    var p = _got("SELECT " + expr + " AS x FROM t")
    var head = String("Project(exprs=[Alias(")
    var tail = String(", \"x\")])\n")
    var end = p.find(tail).or_else(-1)
    assert_true(p.startswith(head) and end > 0, p)
    return String(p[byte = head.byte_length() : end])


def _check(sql: String, want: String, int32_literals: Bool = False) raises:
    assert_equal(_got(sql, int32_literals), want, sql)


def test_group_by_ordinals_and_aliases() raises:
    _check(
        "SELECT k AS kk, count(*) FROM t GROUP BY kk",
        "Project(exprs=[Alias(ColRef(k), \"kk\"), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k AS g, sum(v) FROM t GROUP BY g",
        "ERR: SQL bind error: SELECT column 'k' must appear in GROUP BY"
    )
    _check(
        "SELECT k, count(*) FROM t GROUP BY 1",
        "Project(exprs=[ColRef(k), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, count(*) FROM t GROUP BY 3",
        "ERR: SQL bind error: GROUP BY term out of range - should be between 1 and 2"
    )
    _check(
        "SELECT k, count(*) FROM t GROUP BY 0",
        "ERR: SQL bind error: GROUP BY term out of range - should be between 1 and 2"
    )
    _check(
        "SELECT k, count(*) FROM t GROUP BY -1",
        "ERR: SQL bind error: GROUP BY term out of range - should be between 1 and 2"
    )
    _check(
        "SELECT k, count(*) FROM t GROUP BY 18446744073709551617",
        "ERR: SQL bind error: the GROUP BY ordinal 18446744073709551617 is out of range for BIGINT (DuckDB v1.5.3 raises a Conversion Error: the value is out of range for the destination type INT64)"
    )
    _check(
        "SELECT k, count(*) FROM t GROUP BY 18446744073709551617, k",
        "ERR: SQL bind error: the GROUP BY ordinal 18446744073709551617 is out of range for BIGINT (DuckDB v1.5.3 raises a Conversion Error: the value is out of range for the destination type INT64)"
    )
    _check(
        "SELECT count(*) FROM t GROUP BY 1",
        "ERR: SQL bind error: GROUP BY clause cannot contain aggregates"
    )
    _check(
        "SELECT t.k, count(*) FROM t GROUP BY t.k",
        "Project(exprs=[ColRef(k), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT u.k, count(*) FROM t JOIN u ON t.k = u.k GROUP BY u.k",
        "Project(exprs=[ColRef(k_right), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k_right)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Filter(predicate=BinaryOp(EQ, ColRef(k), ColRef(k_right)))\n"
        "      Join(type=CROSS, on=[])\n"
        "        Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
        "        Scan(path=\"u.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT K, count(*) FROM t GROUP BY k",
        "Project(exprs=[ColRef(k), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k AS x, count(*) FROM t GROUP BY x, 1",
        "Project(exprs=[Alias(ColRef(k), \"x\"), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_computed_and_repeated_keys() raises:
    _check(
        "SELECT k + 1, count(*) FROM t GROUP BY k + 1",
        "Project(exprs=[Alias(ColRef(__grp_key_0), \"(k + 1)\"), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(__grp_key_0)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Project(exprs=[ColRef(k), ColRef(v), ColRef(s), ColRef(g), ColRef(d), ColRef(ts), ColRef(i32), ColRef(dc), ColRef(b), ColRef(f32), ColRef(u64), ColRef(j), Alias(BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), \"__grp_key_0\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k + 1 AS kp, count(*) FROM t GROUP BY 1",
        "Project(exprs=[Alias(ColRef(__grp_key_0), \"kp\"), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(__grp_key_0)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Project(exprs=[ColRef(k), ColRef(v), ColRef(s), ColRef(g), ColRef(d), ColRef(ts), ColRef(i32), ColRef(dc), ColRef(b), ColRef(f32), ColRef(u64), ColRef(j), Alias(BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), \"__grp_key_0\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, count(*) FROM t GROUP BY k, k",
        "Project(exprs=[ColRef(k), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k + 1, count(*) FROM t GROUP BY 1, 1",
        "Project(exprs=[Alias(ColRef(__grp_key_0), \"(k + 1)\"), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(__grp_key_0)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Project(exprs=[ColRef(k), ColRef(v), ColRef(s), ColRef(g), ColRef(d), ColRef(ts), ColRef(i32), ColRef(dc), ColRef(b), ColRef(f32), ColRef(u64), ColRef(j), Alias(BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), \"__grp_key_0\"), Alias(BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), \"__grp_key_1\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT CASE WHEN s = 'A' THEN 1 ELSE 0 END AS c, count(*) FROM t GROUP BY CASE WHEN s = 'A' THEN 1 ELSE 0 END",
        "Project(exprs=[Alias(ColRef(__grp_key_0), \"c\"), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(__grp_key_0)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Project(exprs=[ColRef(k), ColRef(v), ColRef(s), ColRef(g), ColRef(d), ColRef(ts), ColRef(i32), ColRef(dc), ColRef(b), ColRef(f32), ColRef(u64), ColRef(j), Alias(When(WHEN BinaryOp(EQ, ColRef(s), Literal(ScalarValue(utf8, \"A\"))) THEN Literal(ScalarValue(int64, 1)), ELSE Literal(ScalarValue(int64, 0))), \"__grp_key_0\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT CASE WHEN s = 'A' THEN 1 ELSE 0 END, count(*) FROM t GROUP BY CASE WHEN s = 'a' THEN 1 ELSE 0 END",
        "ERR: SQL bind error: SELECT column 's' must appear in GROUP BY"
    )


def test_constant_keys() raises:
    _check(
        "SELECT k, count(*) FROM t GROUP BY k, 'x'",
        "Project(exprs=[ColRef(k), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT 1, k, count(*) FROM t GROUP BY 1, k",
        "Project(exprs=[Alias(Literal(ScalarValue(int64, 1)), \"1\"), ColRef(k), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT 1 AS lit, count(*) FROM t GROUP BY 1",
        "Project(exprs=[Alias(ColRef(__grp_key_0), \"lit\"), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(__grp_key_0)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Project(exprs=[ColRef(k), ColRef(v), ColRef(s), ColRef(g), ColRef(d), ColRef(ts), ColRef(i32), ColRef(dc), ColRef(b), ColRef(f32), ColRef(u64), ColRef(j), Alias(Literal(ScalarValue(int64, 1)), \"__grp_key_0\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT 'x' AS c, k, count(*) FROM t GROUP BY c, k",
        "Project(exprs=[Alias(Literal(ScalarValue(utf8, \"x\")), \"c\"), ColRef(k), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT 'x', count(*) FROM t GROUP BY 'x', k",
        "Project(exprs=[Alias(Literal(ScalarValue(utf8, \"x\")), \"'x'\"), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT d, count(*) FROM t GROUP BY DATE '2021-01-01', d",
        "Project(exprs=[ColRef(d), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(d)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT 1, 2, count(*) FROM t GROUP BY 1, 2",
        "Project(exprs=[Alias(ColRef(__grp_key_0), \"1\"), Alias(ColRef(__grp_key_1), \"2\"), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(__grp_key_0), ColRef(__grp_key_1)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Project(exprs=[ColRef(k), ColRef(v), ColRef(s), ColRef(g), ColRef(d), ColRef(ts), ColRef(i32), ColRef(dc), ColRef(b), ColRef(f32), ColRef(u64), ColRef(j), Alias(Literal(ScalarValue(int64, 1)), \"__grp_key_0\"), Alias(Literal(ScalarValue(int64, 2)), \"__grp_key_1\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT -1 AS m, k, count(*) FROM t GROUP BY 1, k",
        "Project(exprs=[Alias(Literal(ScalarValue(int64, -1)), \"m\"), ColRef(k), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT 1.5 AS f, k, count(*) FROM t GROUP BY f, k",
        "Project(exprs=[Alias(Literal(ScalarValue(float64, 1.5)), \"f\"), ColRef(k), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    # `s` is the input column (a column beats an alias), so the literal is
    # an item beside the keys s and k.
    _check(
        "SELECT 'x' AS s, k, count(*) FROM t GROUP BY s, k",
        "Project(exprs=[Alias(Literal(ScalarValue(utf8, \"x\")), \"s\"), ColRef(k), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(s), ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT TIMESTAMP '2021-01-01 00:00:00' AS c, true AS b2, k, count(*) FROM t GROUP BY 1, 2, k",
        "Project(exprs=[Alias(Literal(ScalarValue(timestamp[us], 1609459200000000)), \"c\"), Alias(Literal(ScalarValue(bool, true)), \"b2\"), ColRef(k), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, 1 FROM t GROUP BY k",
        "Project(exprs=[ColRef(k), Alias(Literal(ScalarValue(int64, 1)), \"1\")])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_grouped_select_list_refusals() raises:
    _check(
        "SELECT * FROM t GROUP BY k",
        "ERR: SQL not supported: SELECT * with aggregation"
    )
    _check(
        "SELECT *, count(*) FROM t GROUP BY 2",
        "ERR: SQL bind error: GROUP BY clause cannot contain aggregates"
    )
    _check(
        "SELECT *, count(*) FROM t GROUP BY 1",
        "ERR: SQL bind error: GROUP BY term names a '*' SELECT item"
    )
    _check(
        "SELECT k, count(*) FROM t GROUP BY sum(v)",
        "ERR: SQL bind error: GROUP BY clause cannot contain aggregates"
    )
    _check(
        "SELECT sum(v) AS sv, count(*) FROM t GROUP BY 1",
        "ERR: SQL bind error: GROUP BY clause cannot contain aggregates"
    )
    _check(
        "SELECT rank() OVER (ORDER BY k) AS r FROM t GROUP BY 1",
        "ERR: SQL bind error: GROUP BY clause cannot contain window functions"
    )
    _check(
        "SELECT k FROM t GROUP BY rank() OVER (ORDER BY k)",
        "ERR: SQL bind error: GROUP BY clause cannot contain window functions"
    )
    _check(
        "SELECT v, count(*) FROM t GROUP BY k",
        "ERR: SQL bind error: SELECT column 'v' must appear in GROUP BY"
    )
    _check(
        "SELECT v + 1, count(*) FROM t GROUP BY k",
        "ERR: SQL bind error: SELECT column 'v' must appear in GROUP BY"
    )
    _check(
        "SELECT nosuchfn(v), count(*) FROM t GROUP BY k",
        "ERR: SQL not supported: scalar function 'nosuchfn'. No UDFs are declared on this catalog either — declare one with `catalog.declare_udf(f)`"
    )
    _check(
        "SELECT k AS kk, count(*) FROM t GROUP BY k",
        "Project(exprs=[Alias(ColRef(k), \"kk\"), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT sum(v) FROM t GROUP BY g",
        "Project(exprs=[ColRef(sum(v))])\n"
        "  Aggregate(group_by=[ColRef(g)], aggs=[SUM(ColRef(v)).alias(\"sum(v)\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT DISTINCT k, count(*) FROM t GROUP BY k",
        "Distinct(all)\n"
        "  Project(exprs=[ColRef(k), ColRef(count_star())])\n"
        "    Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_items_of_the_group_keys_beside_aggregates() raises:
    # A literal reads no column: one value for the one group of a zero-key
    # aggregate, and for every group of a grouped one.
    _check(
        "SELECT 'o' AS src, count(*) AS n FROM t",
        "Project(exprs=[Alias(Literal(ScalarValue(utf8, \"o\")), \"src\"), ColRef(n)])\n"
        "  Aggregate(group_by=[], aggs=[COUNT(*).alias(\"n\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT 'o' AS src, count(*) AS n FROM t WHERE k > 99 GROUP BY k",
        "Project(exprs=[Alias(Literal(ScalarValue(utf8, \"o\")), \"src\"), ColRef(n)])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"n\")])\n"
        "    Filter(predicate=BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 99))))\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    # Over plain column keys the item is computed above the aggregate, named
    # by its DuckDB deparse or its alias; a qualified or differently cased
    # column is the same key.
    _check(
        "SELECT k + 1, count(*) FROM t GROUP BY k",
        "Project(exprs=[Alias(BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), \"(k + 1)\"), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT t.k + 1 AS k1, K + 1 AS k2, count(*) FROM t GROUP BY k",
        "Project(exprs=[Alias(BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), \"k1\"), Alias(BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), \"k2\"), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT CASE WHEN s = 'A' THEN 1 ELSE 0 END AS c, count(*) FROM t GROUP BY s",
        "Project(exprs=[Alias(When(WHEN BinaryOp(EQ, ColRef(s), Literal(ScalarValue(utf8, \"A\"))) THEN Literal(ScalarValue(int64, 1)), ELSE Literal(ScalarValue(int64, 0))), \"c\"), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(s)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k * g AS kg, sum(v) FROM t GROUP BY k, g",
        "Project(exprs=[Alias(BinaryOp(MUL, ColRef(k), ColRef(g)), \"kg\"), ColRef(sum(v))])\n"
        "  Aggregate(group_by=[ColRef(k), ColRef(g)], aggs=[SUM(ColRef(v)).alias(\"sum(v)\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    # A unary predicate, a LIKE and a call over a key are items of the key.
    _check(
        "SELECT s IS NULL AS sn, count(*) FROM t GROUP BY s",
        "Project(exprs=[Alias(" + _got_expr("s IS NULL") + ", \"sn\"), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(s)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT s LIKE 'a%' AS sl, upper(s) AS us, count(*) FROM t GROUP BY s",
        "Project(exprs=[Alias(" + _got_expr("s LIKE 'a%'") + ", \"sl\"), Alias(" + _got_expr("upper(s)") + ", \"us\"), ColRef(count_star())])\n"
        "  Aggregate(group_by=[ColRef(s)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    # A key that shares its name with an aggregate's alias: the item reads
    # the key, the aggregate is computed under an internal name.
    _check(
        "SELECT k + 1 AS k1, count(*) AS k FROM t GROUP BY k",
        "Project(exprs=[Alias(BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), \"k1\"), Alias(ColRef(_agg_as_1_k), \"k\")])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"_agg_as_1_k\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    # DISTINCT over such items, and ORDER BY a literal item.
    _check(
        "SELECT DISTINCT 'o' AS src, k + 1 AS k1 FROM t GROUP BY k",
        "Distinct(all)\n"
        "  Project(exprs=[Alias(Literal(ScalarValue(utf8, \"o\")), \"src\"), Alias(BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), \"k1\")])\n"
        "    Aggregate(group_by=[ColRef(k)], aggs=[])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT 'o' AS src, k, count(*) AS n FROM t GROUP BY k ORDER BY src, k",
        "Sort(keys=[src ASC, k ASC])\n"
        "  Project(exprs=[Alias(Literal(ScalarValue(utf8, \"o\")), \"src\"), ColRef(k), ColRef(n)])\n"
        "    Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"n\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    # HAVING and ORDER BY see the item as they see any output column.
    _check(
        "SELECT k + 1 AS k1, count(*) AS n FROM t GROUP BY k HAVING count(*) > 1 ORDER BY k1",
        "Sort(keys=[k1 ASC])\n"
        "  Project(exprs=[Alias(BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), \"k1\"), ColRef(n)])\n"
        "    Filter(predicate=BinaryOp(GT, ColRef(n), Literal(ScalarValue(int64, 1))))\n"
        "      Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"n\")])\n"
        "        Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_a_bare_integer_literal_beside_an_aggregate_is_integer() raises:
    # As a result list (DuckDB: `SELECT 1 AS one, count(*)` is INTEGER); a
    # literal past INT32 stays BIGINT, and a literal inside an expression is
    # BIGINT as everywhere else in the binder.
    _check(
        "SELECT 1 AS one, 5000000000 AS big, k + 1 AS k1, count(*) AS n FROM t GROUP BY k",
        "Project(exprs=[Alias(Literal(ScalarValue(int32, 1)), \"one\"), Alias(Literal(ScalarValue(int64, 5000000000)), \"big\"), Alias(BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), \"k1\"), ColRef(n)])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"n\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n",
        int32_literals=True,
    )
    # A literal naming an elided constant key is INT32 on the same terms.
    _check(
        "SELECT 1, k, count(*) AS n FROM t GROUP BY 1, k",
        "Project(exprs=[Alias(Literal(ScalarValue(int32, 1)), \"1\"), ColRef(k), ColRef(n)])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"n\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n",
        int32_literals=True,
    )
    # Not a result list (a CTE body, a subquery): BIGINT.
    _check(
        "SELECT 1 AS one, count(*) AS n FROM t",
        "Project(exprs=[Alias(Literal(ScalarValue(int64, 1)), \"one\"), ColRef(n)])\n"
        "  Aggregate(group_by=[], aggs=[COUNT(*).alias(\"n\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


comptime _EXPR_KEY_REFUSAL = (
    "SQL not supported: a SELECT item computed from an expression GROUP BY key"
    " (`(k + 1) * 2` over `GROUP BY k + 1`). The key's own columns are gone"
    " above the aggregate; group by the item itself, or select the key and"
    " compute the item in an outer query"
)


def test_a_bare_null_operand_of_concat_over_an_aggregate() raises:
    # `||` over an aggregate binds after the Aggregate; a bare NULL operand on
    # either side binds as the STRING-typed NULL, so the CASE answers NULL.
    _check(
        "SELECT k, max(s) || NULL AS c FROM t GROUP BY k",
        "Project(exprs=[ColRef(k), Alias(When(WHEN BinaryOp(OR, UnaryOp(IS_NULL, ColRef(_agg_x0)), UnaryOp(IS_NULL, Literal(ScalarValue(null, utf8)))) THEN Literal(ScalarValue(null, utf8)), ELSE StringFnN(op=0, n=2, ColRef(_agg_x0), Literal(ScalarValue(null, utf8)))), \"c\")])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[MAX(ColRef(s)).alias(\"_agg_x0\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, NULL || max(s) AS c FROM t GROUP BY k",
        "Project(exprs=[ColRef(k), Alias(When(WHEN BinaryOp(OR, UnaryOp(IS_NULL, Literal(ScalarValue(null, utf8))), UnaryOp(IS_NULL, ColRef(_agg_x0))) THEN Literal(ScalarValue(null, utf8)), ELSE StringFnN(op=0, n=2, Literal(ScalarValue(null, utf8)), ColRef(_agg_x0))), \"c\")])\n"
        "  Aggregate(group_by=[ColRef(k)], aggs=[MAX(ColRef(s)).alias(\"_agg_x0\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_an_item_reading_a_column_that_is_not_a_key_is_refused() raises:
    # DuckDB v1.5.3: `column "v" must appear in the GROUP BY clause`. The
    # message names the first such column, left to right.
    _check(
        "SELECT k + v, count(*) FROM t GROUP BY k",
        "ERR: SQL bind error: SELECT column 'v' must appear in GROUP BY"
    )
    _check(
        "SELECT k + 1, count(*) FROM t",
        "ERR: SQL bind error: SELECT column 'k' must appear in GROUP BY"
    )
    # A computed key covers its own text only, and an item computed from it
    # is refused by name: its columns are gone above the aggregate.
    _check(
        "SELECT k + 2, count(*) FROM t GROUP BY k + 1",
        "ERR: SQL bind error: SELECT column 'k' must appear in GROUP BY"
    )
    _check(
        "SELECT (k + 1) * 2, count(*) FROM t GROUP BY k + 1",
        String("ERR: ") + _EXPR_KEY_REFUSAL
    )
    _check(
        "SELECT g + (k + 1), count(*) FROM t GROUP BY g, k + 1",
        String("ERR: ") + _EXPR_KEY_REFUSAL
    )
    _check(
        "SELECT CASE WHEN s = 'A' THEN k ELSE g END AS c, count(*) FROM t GROUP BY k, g",
        "ERR: SQL bind error: SELECT column 's' must appear in GROUP BY"
    )
    # Inside a call, a unary predicate and each part of a CASE.
    _check(
        "SELECT upper(j), count(*) FROM t GROUP BY s",
        "ERR: SQL bind error: SELECT column 'j' must appear in GROUP BY"
    )
    _check(
        "SELECT v IS NULL, count(*) FROM t GROUP BY k",
        "ERR: SQL bind error: SELECT column 'v' must appear in GROUP BY"
    )
    _check(
        "SELECT CASE WHEN k > 0 THEN g ELSE 0 END AS c, count(*) FROM t GROUP BY k",
        "ERR: SQL bind error: SELECT column 'g' must appear in GROUP BY"
    )
    _check(
        "SELECT CASE WHEN k > 0 THEN 0 ELSE g END AS c, count(*) FROM t GROUP BY k",
        "ERR: SQL bind error: SELECT column 'g' must appear in GROUP BY"
    )
    # An unknown name is reported as itself, before GROUP BY is named; a
    # window nested in the item is a window beside aggregation.
    _check(
        "SELECT zz + 1, count(*) FROM t GROUP BY k",
        "ERR: SQL bind error: unknown column 'zz'"
    )
    _check(
        "SELECT k + rank() OVER (ORDER BY k) AS x, count(*) FROM t GROUP BY k",
        "ERR: SQL not supported: a window function inside an expression or an"
        " ORDER BY key, in a SELECT that aggregates (select the window as its"
        " own item)"
    )


def test_grouped_order_by() raises:
    _check(
        "SELECT k, sum(v) FROM t GROUP BY k, g ORDER BY g",
        "Project(exprs=[ColRef(k), ColRef(sum(v))])\n"
        "  Sort(keys=[g ASC])\n"
        "    Project(exprs=[ColRef(k), ColRef(sum(v)), ColRef(g)])\n"
        "      Aggregate(group_by=[ColRef(k), ColRef(g)], aggs=[SUM(ColRef(v)).alias(\"sum(v)\")])\n"
        "        Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, sum(v) FROM t GROUP BY k ORDER BY v",
        "ERR: SQL bind error: unknown ORDER BY column 'v'"
    )
    _check(
        "SELECT g FROM t GROUP BY g ORDER BY count(*) DESC, g",
        "Project(exprs=[ColRef(g)])\n"
        "  Sort(keys=[__order_key_0 DESC, g ASC])\n"
        "    Project(exprs=[ColRef(g), Alias(ColRef(_agg_x0), \"__order_key_0\")])\n"
        "      Aggregate(group_by=[ColRef(g)], aggs=[COUNT(*).alias(\"_agg_x0\")])\n"
        "        Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, count(*) FROM t GROUP BY k ORDER BY 2 DESC",
        "Sort(keys=[count_star() DESC])\n"
        "  Project(exprs=[ColRef(k), ColRef(count_star())])\n"
        "    Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, count(*) AS c FROM t GROUP BY k ORDER BY c",
        "Sort(keys=[c ASC])\n"
        "  Project(exprs=[ColRef(k), ColRef(c)])\n"
        "    Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"c\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, count(*) FROM t GROUP BY k ORDER BY count(*)",
        "Sort(keys=[count_star() ASC])\n"
        "  Project(exprs=[ColRef(k), ColRef(count_star())])\n"
        "    Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, count(*) AS n FROM t GROUP BY k ORDER BY n DESC, k",
        "Sort(keys=[n DESC, k ASC])\n"
        "  Project(exprs=[ColRef(k), ColRef(n)])\n"
        "    Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"n\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, count(*) FROM t GROUP BY k ORDER BY sum(v) + 1",
        "Project(exprs=[ColRef(k), ColRef(count_star())])\n"
        "  Sort(keys=[__order_key_0 ASC])\n"
        "    Project(exprs=[ColRef(k), ColRef(count_star()), Alias(BinaryOp(ADD, ColRef(_agg_x0), Literal(ScalarValue(int64, 1))), \"__order_key_0\")])\n"
        "      Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\"), SUM(ColRef(v)).alias(\"_agg_x0\")])\n"
        "        Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, count(*) FROM t GROUP BY k ORDER BY -k",
        "ERR: SQL not supported: unary minus over a GROUP BY / aggregate result (`-sum(v)`, `ORDER BY -count(*)`). The engine does not lower unary minus above an aggregate yet; `sum(v) * -1` is served."
    )
    _check(
        "SELECT k, sum(v) AS s FROM t GROUP BY k ORDER BY s * 2",
        "Project(exprs=[ColRef(k), ColRef(s)])\n"
        "  Sort(keys=[__order_key_0 ASC])\n"
        "    Project(exprs=[ColRef(k), ColRef(s), Alias(BinaryOp(MUL, ColRef(s), Literal(ScalarValue(int64, 2))), \"__order_key_0\")])\n"
        "      Aggregate(group_by=[ColRef(k)], aggs=[SUM(ColRef(v)).alias(\"s\")])\n"
        "        Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, count(*) FROM t GROUP BY k HAVING count(*) > 1 ORDER BY count(*) DESC LIMIT 3",
        "Limit(n=3)\n"
        "  Sort(keys=[count_star() DESC])\n"
        "    Project(exprs=[ColRef(k), ColRef(count_star())])\n"
        "      Filter(predicate=BinaryOp(GT, ColRef(count_star()), Literal(ScalarValue(int64, 1))))\n"
        "        Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "          Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, count(*) FROM t GROUP BY 1 HAVING count(*) > 1",
        "Project(exprs=[ColRef(k), ColRef(count_star())])\n"
        "  Filter(predicate=BinaryOp(GT, ColRef(count_star()), Literal(ScalarValue(int64, 1))))\n"
        "    Aggregate(group_by=[ColRef(k)], aggs=[COUNT(*).alias(\"count_star()\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_unknown_group_key() raises:
    _check(
        "SELECT k, count(*) FROM t GROUP BY zz",
        "ERR: SQL bind error: unknown column 'zz'"
    )
    _check(
        "SELECT k FROM t WHERE k > 0 GROUP BY k HAVING k = 1 ORDER BY k LIMIT 1 OFFSET 0",
        "Limit(n=1)\n"
        "  Sort(keys=[k ASC])\n"
        "    Project(exprs=[ColRef(k)])\n"
        "      Filter(predicate=BinaryOp(EQ, ColRef(k), Literal(ScalarValue(int64, 1))))\n"
        "        Aggregate(group_by=[ColRef(k)], aggs=[])\n"
        "          Filter(predicate=BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 0))))\n"
        "            Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    # `_select` binds one SELECT with nothing pre-bound, so the HAVING's
    # subquery index names no bound subquery; through `bind_statement` it
    # binds (test_sql_bind_in_body).
    _check(
        "SELECT k, sum(v) FROM t GROUP BY k HAVING k > 0 AND sum(v) > (SELECT max(w) FROM u)",
        "ERR: SQL bind error: dangling scalar-subquery index"
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
