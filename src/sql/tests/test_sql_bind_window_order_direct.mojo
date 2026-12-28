# =============================================================================
# Direct tests of window functions, ORDER BY, LIMIT / OFFSET and DISTINCT
# (sql_bind_window_order)
# =============================================================================
#
# Each query is parsed and bound by a small local pipeline (scan, WHERE, the
# window or projection binder, DISTINCT, ORDER BY, LIMIT, the final prune)
# over one table or a cross join; the test compares the plan text or the
# binder's message.
#   1. Each window function lowers to one PARTITION BY node with its own
#      `PF_*` function; with no ORDER BY the default frame is the whole
#      partition and with one it is RANGE ... CURRENT ROW; a written frame is
#      kept; value windows carry their offset and DEFAULT; `*` beside a
#      window expands to the table's columns; an unknown column, a window
#      beside GROUP BY over a column that is not a group key, and a missing
#      argument are refused.
#   2. A window named like an input column is computed under an internal
#      name; a qualified window column resolves through the join scope.
#   3. ORDER BY: a column key, an ordinal (range-checked), a SELECT item's
#      expression or alias, and an expression carried as a hidden column
#      and pruned at the root, beside a window too; refusals for non-integer
#      literals, hidden keys under DISTINCT, and a key two items share.
#   4. NULLS FIRST / LAST: the placement list is built only when a key asks,
#      a key that does not ask gets the derived default.
#      The same holds for a window's ORDER BY: a deviating placement shows in
#      the PartitionBy order, NULLS LAST or an omitted one leaves it as
#      before, and two windows differing only by placement stay two nodes.
#   5. LIMIT / OFFSET bind one limit node; OFFSET without LIMIT is refused.
#   6. A written frame DuckDB refuses raises DuckDB's error, for every
#      function: the frame shapes its parser refuses, a RANGE offset
#      without exactly one ORDER BY key, and a RANGE offset over a VARCHAR or
#      BOOLEAN key; the frames it allows bind.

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


def _select(stmt: SelectStmt, cat: SqlCatalog) raises -> LogicalPlan:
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


def _got(sql: String) raises -> String:
    """The bound plan's text, or `ERR: ` and the binder's message."""
    var cat = _catalog()
    try:
        var st = parse_sql(tokenize(sql))
        return String(_select(st.query, cat))
    except e:
        return String("ERR: ") + String(e)


def _check(sql: String, want: String) raises:
    assert_equal(_got(sql), want, sql)


def test_window_functions() raises:
    _check(
        "SELECT k, row_number() OVER (PARTITION BY g ORDER BY v) AS rn FROM t",
        "Project(exprs=[ColRef(k), ColRef(rn)])\n"
        "  PartitionBy(partition=[g], order=[v ASC], funcs=[ROW_NUMBER(, offset=0, frame=RANGE[0:0..2:0]) AS rn])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT rank() OVER (ORDER BY k), dense_rank() OVER (ORDER BY k), percent_rank() OVER (ORDER BY k), cume_dist() OVER (ORDER BY k), ntile(4) OVER (ORDER BY k) FROM t",
        "Project(exprs=[ColRef(_w0), ColRef(_w1), ColRef(_w2), ColRef(_w3), ColRef(_w4)])\n"
        "  PartitionBy(partition=[], order=[k ASC], funcs=[NTILE(, offset=4, frame=RANGE[0:0..2:0]) AS _w4])\n"
        "    PartitionBy(partition=[], order=[k ASC], funcs=[CUME_DIST(, offset=0, frame=RANGE[0:0..2:0]) AS _w3])\n"
        "      PartitionBy(partition=[], order=[k ASC], funcs=[PERCENT_RANK(, offset=0, frame=RANGE[0:0..2:0]) AS _w2])\n"
        "        PartitionBy(partition=[], order=[k ASC], funcs=[DENSE_RANK(, offset=0, frame=RANGE[0:0..2:0]) AS _w1])\n"
        "          PartitionBy(partition=[], order=[k ASC], funcs=[RANK(, offset=0, frame=RANGE[0:0..2:0]) AS _w0])\n"
        "            Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT sum(v) OVER (PARTITION BY g) AS s1, sum(v) OVER (PARTITION BY g ORDER BY k) AS s2, count(*) OVER () AS c, avg(v) OVER (ORDER BY k ROWS BETWEEN 1 PRECEDING AND CURRENT ROW) AS a, min(v) OVER (), max(v) OVER () FROM t",
        "Project(exprs=[ColRef(s1), ColRef(s2), ColRef(c), ColRef(a), ColRef(_w4), ColRef(_w5)])\n"
        "  PartitionBy(partition=[], order=[], funcs=[MAX(v, offset=0, frame=ROWS[0:0..4:0]) AS _w5])\n"
        "    PartitionBy(partition=[], order=[], funcs=[MIN(v, offset=0, frame=ROWS[0:0..4:0]) AS _w4])\n"
        "      PartitionBy(partition=[], order=[k ASC], funcs=[AVG(v, offset=0, frame=ROWS[1:1..2:0]) AS a])\n"
        "        PartitionBy(partition=[], order=[], funcs=[COUNT(, offset=0, frame=ROWS[0:0..4:0]) AS c])\n"
        "          PartitionBy(partition=[g], order=[k ASC], funcs=[SUM(v, offset=0, frame=RANGE[0:0..2:0]) AS s2])\n"
        "            PartitionBy(partition=[g], order=[], funcs=[SUM(v, offset=0, frame=ROWS[0:0..4:0]) AS s1])\n"
        "              Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT lag(v) OVER (ORDER BY k) AS l1, lead(v, 2, 0) OVER (ORDER BY k) AS l2, lag(s, 1, 'x') OVER (ORDER BY k) AS l3, lag(d, 1, DATE '2021-01-01') OVER (ORDER BY k) AS l4, lag(v, 1, 1.5) OVER (ORDER BY k) AS l5, first_value(v) OVER (ORDER BY k) AS f, last_value(v) OVER (ORDER BY k) AS la, nth_value(v, 2) OVER (ORDER BY k) AS n FROM t",
        "Project(exprs=[ColRef(l1), ColRef(l2), ColRef(l3), ColRef(l4), ColRef(l5), ColRef(f), ColRef(la), ColRef(n)])\n"
        "  PartitionBy(partition=[], order=[k ASC], funcs=[NTH_VALUE(v, offset=2, frame=RANGE[0:0..2:0]) AS n])\n"
        "    PartitionBy(partition=[], order=[k ASC], funcs=[LAST_VALUE(v, offset=0, frame=RANGE[0:0..2:0]) AS la])\n"
        "      PartitionBy(partition=[], order=[k ASC], funcs=[FIRST_VALUE(v, offset=0, frame=RANGE[0:0..2:0]) AS f])\n"
        "        PartitionBy(partition=[], order=[k ASC], funcs=[LAG(v, offset=1, default=ScalarValue(float64, 1.5), frame=RANGE[0:0..2:0]) AS l5])\n"
        "          PartitionBy(partition=[], order=[k ASC], funcs=[LAG(d, offset=1, default=ScalarValue(date32, 18628), frame=RANGE[0:0..2:0]) AS l4])\n"
        "            PartitionBy(partition=[], order=[k ASC], funcs=[LAG(s, offset=1, default=ScalarValue(utf8, \"x\"), frame=RANGE[0:0..2:0]) AS l3])\n"
        "              PartitionBy(partition=[], order=[k ASC], funcs=[LEAD(v, offset=2, default=ScalarValue(int64, 0), frame=RANGE[0:0..2:0]) AS l2])\n"
        "                PartitionBy(partition=[], order=[k ASC], funcs=[LAG(v, offset=1, frame=RANGE[0:0..2:0]) AS l1])\n"
        "                  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT sum(v) OVER (ORDER BY k RANGE BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS a, sum(v) OVER (ORDER BY k ROWS BETWEEN 2 PRECEDING AND 2 FOLLOWING) AS b, sum(v) OVER (ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING) AS c FROM t",
        "Project(exprs=[ColRef(a), Alias(ColRef(_w_shadow_1_b), \"b\"), ColRef(c)])\n"
        "  PartitionBy(partition=[], order=[], funcs=[SUM(v, offset=0, frame=ROWS[0:0..4:0]) AS c])\n"
        "    PartitionBy(partition=[], order=[k ASC], funcs=[SUM(v, offset=0, frame=ROWS[1:2..3:2]) AS _w_shadow_1_b])\n"
        "      PartitionBy(partition=[], order=[k ASC], funcs=[SUM(v, offset=0, frame=RANGE[0:0..2:0]) AS a])\n"
        "        Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT count(k) OVER (PARTITION BY g ORDER BY k DESC) AS c FROM t",
        "Project(exprs=[ColRef(c)])\n"
        "  PartitionBy(partition=[g], order=[k DESC], funcs=[COUNT(k, offset=0, frame=RANGE[0:0..2:0]) AS c])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT lag(v, -1) OVER (ORDER BY k) AS l FROM t",
        "Project(exprs=[ColRef(l)])\n"
        "  PartitionBy(partition=[], order=[k ASC], funcs=[LAG(v, offset=-1, frame=RANGE[0:0..2:0]) AS l])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, row_number() OVER (ORDER BY k) FROM t",
        "Project(exprs=[ColRef(k), ColRef(_w0)])\n"
        "  PartitionBy(partition=[], order=[k ASC], funcs=[ROW_NUMBER(, offset=0, frame=RANGE[0:0..2:0]) AS _w0])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k + 1 AS kp, rank() OVER (ORDER BY k) AS r FROM t",
        "Project(exprs=[Alias(BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), \"kp\"), ColRef(r)])\n"
        "  PartitionBy(partition=[], order=[k ASC], funcs=[RANK(, offset=0, frame=RANGE[0:0..2:0]) AS r])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_window_refusals() raises:
    _check(
        "SELECT sum(zz) OVER () FROM t",
        "ERR: SQL bind error: unknown window aggregate column 'zz'"
    )
    _check(
        "SELECT lag(zz) OVER (ORDER BY k) FROM t",
        "ERR: SQL bind error: unknown window function column 'zz'"
    )
    _check(
        "SELECT sum(v) OVER (PARTITION BY zz) FROM t",
        "ERR: SQL bind error: unknown PARTITION BY column 'zz'"
    )
    _check(
        "SELECT sum(v) OVER (ORDER BY zz) FROM t",
        "ERR: SQL bind error: unknown ORDER BY column 'zz' in OVER clause"
    )
    _check(
        "SELECT *, rank() OVER (ORDER BY k) FROM t",
        "Project(exprs=[ColRef(k), ColRef(v), ColRef(s), ColRef(g), ColRef(d), ColRef(ts), ColRef(i32), ColRef(dc), ColRef(b), ColRef(f32), ColRef(u64), ColRef(j), ColRef(_w0)])\n"
        "  PartitionBy(partition=[], order=[k ASC], funcs=[RANK(, offset=0, frame=RANGE[0:0..2:0]) AS _w0])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, sum(v) OVER () FROM t GROUP BY k",
        "ERR: SQL bind error: SELECT column 'v' must appear in GROUP BY"
    )
    _check(
        "SELECT lag(v, 1, DATE '2021-02-30') OVER (ORDER BY k) FROM t",
        "ERR: SQL bind error: date out of range '2021-02-30'"
    )


def test_written_frames_duckdb_refuses_raise_its_error() raises:
    var syntax = String("ERR: SQL syntax error: ")
    _check(
        "SELECT sum(v) OVER (ORDER BY k ROWS BETWEEN UNBOUNDED FOLLOWING AND UNBOUNDED FOLLOWING) FROM t",
        syntax + "frame start cannot be UNBOUNDED FOLLOWING",
    )
    _check(
        "SELECT row_number() OVER (ORDER BY k ROWS BETWEEN CURRENT ROW AND UNBOUNDED PRECEDING) FROM t",
        syntax + "frame end cannot be UNBOUNDED PRECEDING",
    )
    _check(
        "SELECT lag(v) OVER (ORDER BY k ROWS BETWEEN 1 FOLLOWING AND 1 PRECEDING) FROM t",
        syntax + "frame starting from following row cannot have preceding rows",
    )
    _check(
        "SELECT count(*) OVER (ORDER BY k ROWS BETWEEN 2 FOLLOWING AND CURRENT ROW) FROM t",
        syntax + "frame starting from following row cannot have preceding rows",
    )
    # The shorthand stands for `BETWEEN 2 FOLLOWING AND CURRENT ROW` and gets
    # its sentence.
    _check(
        "SELECT count(*) OVER (ORDER BY k RANGE 2 FOLLOWING) FROM t",
        syntax + "frame starting from following row cannot have preceding rows",
    )
    _check(
        "SELECT first_value(v) OVER (ORDER BY k RANGE BETWEEN CURRENT ROW AND 1 PRECEDING) FROM t",
        syntax + "frame starting from current row cannot have preceding rows",
    )
    var one_key = String(
        "ERR: SQL bind error: RANGE frames must have only one ORDER BY expression"
    )
    _check("SELECT sum(v) OVER (RANGE BETWEEN 1 PRECEDING AND CURRENT ROW) FROM t", one_key)
    _check(
        "SELECT rank() OVER (ORDER BY k, g RANGE BETWEEN CURRENT ROW AND 1 FOLLOWING) FROM t",
        one_key,
    )
    _check(
        "SELECT sum(v) OVER (ORDER BY s RANGE BETWEEN 1 PRECEDING AND CURRENT ROW) FROM t",
        "ERR: SQL bind error: a RANGE frame with an offset subtracts the offset"
        " from the ORDER BY key, and 's' is VARCHAR, which has no `-` (DuckDB:"
        " no function matches '-(VARCHAR, INTEGER_LITERAL)')",
    )
    # DuckDB names the operator of the first bound with an offset: FOLLOWING
    # adds, and DESC turns PRECEDING into an addition.
    _check(
        "SELECT sum(v) OVER (ORDER BY b RANGE BETWEEN CURRENT ROW AND 1 FOLLOWING) FROM t",
        "ERR: SQL bind error: a RANGE frame with an offset adds the offset to"
        " the ORDER BY key, and 'b' is BOOLEAN, which has no `+` (DuckDB:"
        " no function matches '+(BOOLEAN, INTEGER_LITERAL)')",
    )
    _check(
        "SELECT sum(v) OVER (ORDER BY b DESC RANGE BETWEEN 1 PRECEDING AND 1 FOLLOWING) FROM t",
        "ERR: SQL bind error: a RANGE frame with an offset adds the offset to"
        " the ORDER BY key, and 'b' is BOOLEAN, which has no `+` (DuckDB:"
        " no function matches '+(BOOLEAN, INTEGER_LITERAL)')",
    )
    # What DuckDB allows binds: RANGE without an offset over two keys or a
    # VARCHAR key, a RANGE offset over one numeric or temporal key, and ROWS
    # offsets with no ORDER BY.
    _check(
        "SELECT sum(v) OVER (ORDER BY k, s RANGE BETWEEN CURRENT ROW AND UNBOUNDED FOLLOWING) AS a,"
        " count(*) OVER (ORDER BY i32 RANGE BETWEEN 2 PRECEDING AND 3 FOLLOWING) AS b,"
        " min(v) OVER (ORDER BY d DESC RANGE BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS c,"
        " max(v) OVER (ROWS BETWEEN 1 FOLLOWING AND 2 FOLLOWING) AS e FROM t",
        "Project(exprs=[ColRef(a), Alias(ColRef(_w_shadow_1_b), \"b\"), ColRef(c), ColRef(e)])\n"
        "  PartitionBy(partition=[], order=[], funcs=[MAX(v, offset=0, frame=ROWS[3:1..3:2]) AS e])\n"
        "    PartitionBy(partition=[], order=[d DESC], funcs=[MIN(v, offset=0, frame=RANGE[0:0..1:1]) AS c])\n"
        "      PartitionBy(partition=[], order=[i32 ASC], funcs=[COUNT(, offset=0, frame=RANGE[1:2..3:3]) AS _w_shadow_1_b])\n"
        "        PartitionBy(partition=[], order=[k ASC, s ASC], funcs=[SUM(v, offset=0, frame=RANGE[2:0..4:0]) AS a])\n"
        "          Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n",
    )


def test_window_names_and_cross_join_scope() raises:
    _check(
        "SELECT max(v) OVER (PARTITION BY g) AS v FROM t",
        "Project(exprs=[Alias(ColRef(_w_shadow_0_v), \"v\")])\n"
        "  PartitionBy(partition=[g], order=[], funcs=[MAX(v, offset=0, frame=ROWS[0:0..4:0]) AS _w_shadow_0_v])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT count(*) OVER (PARTITION BY mm.k) AS c FROM kk, mm",
        "Project(exprs=[ColRef(c)])\n"
        "  PartitionBy(partition=[k_right], order=[], funcs=[COUNT(, offset=0, frame=ROWS[0:0..4:0]) AS c])\n"
        "    Join(type=CROSS, on=[])\n"
        "      Scan(path=\"kk.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
        "      Scan(path=\"mm.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT sum(mm.b) OVER (), lag(mm.k) OVER (ORDER BY kk.k) FROM kk, mm",
        "Project(exprs=[ColRef(_w0), ColRef(_w1)])\n"
        "  PartitionBy(partition=[], order=[k ASC], funcs=[LAG(k_right, offset=1, frame=RANGE[0:0..2:0]) AS _w1])\n"
        "    PartitionBy(partition=[], order=[], funcs=[SUM(b, offset=0, frame=ROWS[0:0..4:0]) AS _w0])\n"
        "      Join(type=CROSS, on=[])\n"
        "        Scan(path=\"kk.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
        "        Scan(path=\"mm.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT sum(zz.b) OVER () FROM kk, mm",
        "ERR: SQL bind error: unknown column 'zz.b'"
    )
    _check(
        "SELECT k AS r, rank() OVER (ORDER BY k) AS r FROM t",
        "Project(exprs=[Alias(ColRef(k), \"r\"), ColRef(r)])\n"
        "  PartitionBy(partition=[], order=[k ASC], funcs=[RANK(, offset=0, frame=RANGE[0:0..2:0]) AS r])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_order_by_keys() raises:
    _check(
        "SELECT k, v FROM t WHERE k > 1 ORDER BY v DESC LIMIT 3",
        "Limit(n=3)\n"
        "  Sort(keys=[v DESC])\n"
        "    Project(exprs=[ColRef(k), ColRef(v)])\n"
        "      Filter(predicate=BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))))\n"
        "        Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, v FROM t ORDER BY 2, 1",
        "Sort(keys=[v ASC, k ASC])\n"
        "  Project(exprs=[ColRef(k), ColRef(v)])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, v FROM t ORDER BY 0",
        "ERR: SQL bind error: ORDER term out of range - should be between 1 and 2"
    )
    _check(
        "SELECT k, v FROM t ORDER BY 3",
        "ERR: SQL bind error: ORDER term out of range - should be between 1 and 2"
    )
    _check(
        "SELECT k, v FROM t ORDER BY 1.5",
        "ERR: SQL bind error: ORDER BY non-integer literal has no effect. (DuckDB v1.5.3 refuses it with this sentence: only an INTEGER literal is an ordinal, and a constant key orders nothing.)"
    )
    _check(
        "SELECT k, v FROM t ORDER BY 'x'",
        "ERR: SQL bind error: ORDER BY non-integer literal has no effect. (DuckDB v1.5.3 refuses it with this sentence: only an INTEGER literal is an ordinal, and a constant key orders nothing.)"
    )
    _check(
        "SELECT k, v FROM t ORDER BY 18446744073709551617",
        "ERR: SQL bind error: the ORDER BY ordinal 18446744073709551617 is out of range for BIGINT (DuckDB v1.5.3 raises a Conversion Error: the value is out of range for the destination type INT64)"
    )
    _check(
        "SELECT k, v FROM t ORDER BY -k",
        "Project(exprs=[ColRef(k), ColRef(v)])\n"
        "  Sort(keys=[__order_key_0 ASC])\n"
        "    Project(exprs=[ColRef(k), ColRef(v), Alias(UnaryOp(NEGATE, ColRef(k)), \"__order_key_0\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, v FROM t ORDER BY abs(k - 3)",
        "Project(exprs=[ColRef(k), ColRef(v)])\n"
        "  Sort(keys=[__order_key_0 ASC])\n"
        "    Project(exprs=[ColRef(k), ColRef(v), Alias(UnaryOp(ABS, BinaryOp(SUB, ColRef(k), Literal(ScalarValue(int64, 3)))), \"__order_key_0\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k AS a, v AS k FROM t ORDER BY -k",
        "Project(exprs=[ColRef(a), ColRef(k)])\n"
        "  Sort(keys=[__order_key_0 ASC])\n"
        "    Project(exprs=[Alias(ColRef(k), \"a\"), Alias(ColRef(v), \"k\"), Alias(UnaryOp(NEGATE, ColRef(k)), \"__order_key_0\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k AS a, v AS k FROM t ORDER BY k",
        "Sort(keys=[k ASC])\n"
        "  Project(exprs=[Alias(ColRef(k), \"a\"), Alias(ColRef(v), \"k\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k * 2 AS b FROM t ORDER BY b * 2",
        "Project(exprs=[ColRef(b)])\n"
        "  Sort(keys=[__order_key_0 ASC])\n"
        "    Project(exprs=[Alias(BinaryOp(MUL, ColRef(k), Literal(ScalarValue(int64, 2))), \"b\"), Alias(BinaryOp(MUL, ColRef(b), Literal(ScalarValue(int64, 2))), \"__order_key_0\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, k + 1 FROM t ORDER BY k + 1",
        "Sort(keys=[expr ASC])\n"
        "  Project(exprs=[ColRef(k), BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1)))])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t ORDER BY zz",
        "ERR: SQL bind error: unknown ORDER BY column 'zz'"
    )
    _check(
        "SELECT * FROM t ORDER BY -k",
        "Project(exprs=[ColRef(k), ColRef(v), ColRef(s), ColRef(g), ColRef(d), ColRef(ts), ColRef(i32), ColRef(dc), ColRef(b), ColRef(f32), ColRef(u64), ColRef(j)])\n"
        "  Sort(keys=[__order_key_0 ASC])\n"
        "    Project(exprs=[ColRef(k), ColRef(v), ColRef(s), ColRef(g), ColRef(d), ColRef(ts), ColRef(i32), ColRef(dc), ColRef(b), ColRef(f32), ColRef(u64), ColRef(j), Alias(UnaryOp(NEGATE, ColRef(k)), \"__order_key_0\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT * FROM t ORDER BY v",
        "Sort(keys=[v ASC])\n"
        "  Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT v FROM t ORDER BY k",
        "Project(exprs=[ColRef(v)])\n"
        "  Sort(keys=[k ASC])\n"
        "    Project(exprs=[ColRef(v), ColRef(k)])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT v AS k FROM t ORDER BY k DESC",
        "Sort(keys=[k DESC])\n"
        "  Project(exprs=[Alias(ColRef(v), \"k\")])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k AS x, v AS x FROM t ORDER BY 1",
        "ERR: SQL not supported: ORDER BY 1 names the output column `x`, and another SELECT item has the same name. The sort resolves its key by NAME, so it could order by the wrong one. Give the items distinct aliases."
    )
    _check(
        "SELECT mm.k FROM kk, mm ORDER BY mm.k",
        "Project(exprs=[ColRef(k_right)])\n"
        "  Sort(keys=[k_right ASC])\n"
        "    Project(exprs=[ColRef(k_right), ColRef(k_right)])\n"
        "      Join(type=CROSS, on=[])\n"
        "        Scan(path=\"kk.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
        "        Scan(path=\"mm.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT kk.k FROM kk, mm ORDER BY zz.k",
        "Sort(keys=[k ASC])\n"
        "  Project(exprs=[ColRef(k)])\n"
        "    Join(type=CROSS, on=[])\n"
        "      Scan(path=\"kk.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
        "      Scan(path=\"mm.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_order_by_under_distinct_and_windows() raises:
    _check(
        "SELECT DISTINCT k FROM t ORDER BY v",
        "ERR: SQL bind error: unknown ORDER BY column 'v'"
    )
    _check(
        "SELECT DISTINCT k FROM t ORDER BY k",
        "Sort(keys=[k ASC])\n"
        "  Distinct(all)\n"
        "    Project(exprs=[ColRef(k)])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT DISTINCT k FROM t ORDER BY -k",
        "ERR: SQL not supported: ORDER BY an expression that no SELECT item produces, under SELECT DISTINCT. The key would be a hidden column, which would widen the DISTINCT key and change the row count. Select the expression (and ORDER BY its position or alias), or order by a column."
    )
    _check(
        "SELECT DISTINCT k, k + 1 FROM t ORDER BY k + 1",
        "Sort(keys=[expr ASC])\n"
        "  Distinct(all)\n"
        "    Project(exprs=[ColRef(k), BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1)))])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, rank() OVER (ORDER BY k) AS r FROM t ORDER BY -k",
        "Project(exprs=[ColRef(k), ColRef(r)])\n"
        "  Sort(keys=[__order_key_0 ASC])\n"
        "    Project(exprs=[ColRef(k), ColRef(r), Alias(UnaryOp(NEGATE, ColRef(k)), \"__order_key_0\")])\n"
        "      PartitionBy(partition=[], order=[k ASC], funcs=[RANK(, offset=0, frame=RANGE[0:0..2:0]) AS r])\n"
        "        Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, rank() OVER (ORDER BY k) AS r FROM t ORDER BY r",
        "Sort(keys=[r ASC])\n"
        "  Project(exprs=[ColRef(k), ColRef(r)])\n"
        "    PartitionBy(partition=[], order=[k ASC], funcs=[RANK(, offset=0, frame=RANGE[0:0..2:0]) AS r])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, s, row_number() OVER (ORDER BY k) AS rn FROM t ORDER BY 3",
        "Sort(keys=[rn ASC])\n"
        "  Project(exprs=[ColRef(k), ColRef(s), ColRef(rn)])\n"
        "    PartitionBy(partition=[], order=[k ASC], funcs=[ROW_NUMBER(, offset=0, frame=RANGE[0:0..2:0]) AS rn])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k, row_number() OVER (ORDER BY k) AS rn FROM t ORDER BY rn DESC LIMIT 1",
        "Limit(n=1)\n"
        "  Sort(keys=[rn DESC])\n"
        "    Project(exprs=[ColRef(k), ColRef(rn)])\n"
        "      PartitionBy(partition=[], order=[k ASC], funcs=[ROW_NUMBER(, offset=0, frame=RANGE[0:0..2:0]) AS rn])\n"
        "        Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT DISTINCT k, row_number() OVER (ORDER BY k) AS rn FROM t",
        "Distinct(all)\n"
        "  Project(exprs=[ColRef(k), ColRef(rn)])\n"
        "    PartitionBy(partition=[], order=[k ASC], funcs=[ROW_NUMBER(, offset=0, frame=RANGE[0:0..2:0]) AS rn])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_nulls_placement_limit_offset() raises:
    _check(
        "SELECT k FROM t ORDER BY k NULLS LAST, v",
        "Project(exprs=[ColRef(k)])\n"
        "  Sort(keys=[k ASC, v ASC])\n"
        "    Project(exprs=[ColRef(k), ColRef(v)])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t ORDER BY k DESC NULLS FIRST",
        "Sort(keys=[k DESC NULLS FIRST])\n"
        "  Project(exprs=[ColRef(k)])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t ORDER BY k ASC",
        "Sort(keys=[k ASC])\n"
        "  Project(exprs=[ColRef(k)])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t LIMIT 2 OFFSET 1",
        "Limit(n=2, offset=1)\n"
        "  Project(exprs=[ColRef(k)])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k FROM t OFFSET 1",
        "ERR: SQL not supported: OFFSET without LIMIT — this dialect honours an OFFSET only as part of a row window, so write `LIMIT <n> OFFSET 1` with an explicit row count. (Refused rather than ignored: silently dropping the OFFSET would return every row.)"
    )
    _check(
        "SELECT k, v FROM t ORDER BY k LIMIT 5 OFFSET 2",
        "Limit(n=5, offset=2)\n"
        "  Sort(keys=[k ASC])\n"
        "    Project(exprs=[ColRef(k), ColRef(v)])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT * FROM t ORDER BY k LIMIT 2",
        "Limit(n=2)\n"
        "  Sort(keys=[k ASC])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT DISTINCT k FROM t",
        "Distinct(all)\n"
        "  Project(exprs=[ColRef(k)])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_window_nulls_placement_in_partition_by_order() raises:
    _check(
        "SELECT row_number() OVER (ORDER BY k NULLS FIRST) AS rn FROM t",
        "Project(exprs=[ColRef(rn)])\n"
        "  PartitionBy(partition=[], order=[k ASC NULLS FIRST], funcs=[ROW_NUMBER(, offset=0, frame=RANGE[0:0..2:0]) AS rn])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT row_number() OVER (ORDER BY k DESC NULLS FIRST) AS rn FROM t",
        "Project(exprs=[ColRef(rn)])\n"
        "  PartitionBy(partition=[], order=[k DESC NULLS FIRST], funcs=[ROW_NUMBER(, offset=0, frame=RANGE[0:0..2:0]) AS rn])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT row_number() OVER (ORDER BY k NULLS LAST) AS rn FROM t",
        "Project(exprs=[ColRef(rn)])\n"
        "  PartitionBy(partition=[], order=[k ASC], funcs=[ROW_NUMBER(, offset=0, frame=RANGE[0:0..2:0]) AS rn])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT row_number() OVER (ORDER BY k DESC NULLS LAST) AS rn FROM t",
        "Project(exprs=[ColRef(rn)])\n"
        "  PartitionBy(partition=[], order=[k DESC], funcs=[ROW_NUMBER(, offset=0, frame=RANGE[0:0..2:0]) AS rn])\n"
        "    Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_windows_differing_only_by_nulls_placement_stay_separate() raises:
    _check(
        "SELECT rank() OVER (ORDER BY k) AS a, rank() OVER (ORDER BY k NULLS FIRST) AS b FROM t",
        "Project(exprs=[ColRef(a), Alias(ColRef(_w_shadow_1_b), \"b\")])\n"
        "  PartitionBy(partition=[], order=[k ASC NULLS FIRST], funcs=[RANK(, offset=0, frame=RANGE[0:0..2:0]) AS _w_shadow_1_b])\n"
        "    PartitionBy(partition=[], order=[k ASC], funcs=[RANK(, offset=0, frame=RANGE[0:0..2:0]) AS a])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def test_window_star_arguments_and_order_alias_refs() raises:
    _check(
        "SELECT sum(*) OVER () FROM t",
        "ERR: SQL bind error: window aggregate requires an argument column (only COUNT(*) OVER may omit it)"
    )
    _check(
        "SELECT max(*) OVER (ORDER BY k) FROM t",
        "ERR: SQL bind error: window aggregate requires an argument column (only COUNT(*) OVER may omit it)"
    )
    _check(
        "SELECT k * 2 AS dbl FROM t ORDER BY dbl * 2",
        "ERR: SQL not supported: the ORDER BY expression names the SELECT alias `dbl`, which is not an input column. DuckDB substitutes the aliased expression; this binder does not yet. Repeat the aliased expression in ORDER BY, or order by the alias alone (`ORDER BY dbl`)."
    )
    _check(
        "SELECT k * 2 AS dbl FROM t ORDER BY -dbl",
        "ERR: SQL not supported: the ORDER BY expression names the SELECT alias `dbl`, which is not an input column. DuckDB substitutes the aliased expression; this binder does not yet. Repeat the aliased expression in ORDER BY, or order by the alias alone (`ORDER BY dbl`)."
    )
    _check(
        "SELECT k * 2 AS dbl FROM t ORDER BY abs(dbl)",
        "ERR: SQL not supported: the ORDER BY expression names the SELECT alias `dbl`, which is not an input column. DuckDB substitutes the aliased expression; this binder does not yet. Repeat the aliased expression in ORDER BY, or order by the alias alone (`ORDER BY dbl`)."
    )
    _check(
        "SELECT k * 2 AS dbl FROM t ORDER BY CASE WHEN dbl > 1 THEN 1 ELSE 0 END",
        "ERR: SQL not supported: the ORDER BY expression names the SELECT alias `dbl`, which is not an input column. DuckDB substitutes the aliased expression; this binder does not yet. Repeat the aliased expression in ORDER BY, or order by the alias alone (`ORDER BY dbl`)."
    )
    _check(
        "SELECT k * 2 AS dbl FROM t ORDER BY CASE WHEN k > 1 THEN dbl ELSE 0 END",
        "ERR: SQL not supported: the ORDER BY expression names the SELECT alias `dbl`, which is not an input column. DuckDB substitutes the aliased expression; this binder does not yet. Repeat the aliased expression in ORDER BY, or order by the alias alone (`ORDER BY dbl`)."
    )
    _check(
        "SELECT k * 2 AS dbl FROM t ORDER BY CASE WHEN k > 1 THEN 1 ELSE dbl END",
        "ERR: SQL not supported: the ORDER BY expression names the SELECT alias `dbl`, which is not an input column. DuckDB substitutes the aliased expression; this binder does not yet. Repeat the aliased expression in ORDER BY, or order by the alias alone (`ORDER BY dbl`)."
    )
    _check(
        "SELECT k * 2 AS dbl FROM t ORDER BY k + 1, CASE WHEN k > 1 THEN 1 ELSE 0 END",
        "Project(exprs=[ColRef(dbl)])\n"
        "  Sort(keys=[__order_key_0 ASC, __order_key_1 ASC])\n"
        "    Project(exprs=[Alias(BinaryOp(MUL, ColRef(k), Literal(ScalarValue(int64, 2))), \"dbl\"), Alias(BinaryOp(ADD, ColRef(k), Literal(ScalarValue(int64, 1))), \"__order_key_0\"), Alias(When(WHEN BinaryOp(GT, ColRef(k), Literal(ScalarValue(int64, 1))) THEN Literal(ScalarValue(int64, 1)), ELSE Literal(ScalarValue(int64, 0))), \"__order_key_1\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k * 2 AS dbl FROM t ORDER BY abs(k), k - 1",
        "Project(exprs=[ColRef(dbl)])\n"
        "  Sort(keys=[__order_key_0 ASC, __order_key_1 ASC])\n"
        "    Project(exprs=[Alias(BinaryOp(MUL, ColRef(k), Literal(ScalarValue(int64, 2))), \"dbl\"), Alias(UnaryOp(ABS, ColRef(k)), \"__order_key_0\"), Alias(BinaryOp(SUB, ColRef(k), Literal(ScalarValue(int64, 1))), \"__order_key_1\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k * 2 AS dbl FROM t ORDER BY k * 2 + dbl",
        "ERR: SQL not supported: the ORDER BY expression names the SELECT alias `dbl`, which is not an input column. DuckDB substitutes the aliased expression; this binder does not yet. Repeat the aliased expression in ORDER BY, or order by the alias alone (`ORDER BY dbl`)."
    )
    _check(
        "SELECT max(k) FROM t ORDER BY max(k)",
        "Sort(keys=[max(k) ASC])\n"
        "  Project(exprs=[ColRef(max(k))])\n"
        "    Aggregate(group_by=[], aggs=[MAX(ColRef(k)).alias(\"max(k)\")])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT k AS w, count(*) FROM t GROUP BY k ORDER BY w * 2",
        "ERR: SQL not supported: the ORDER BY expression names the SELECT alias `w`, which is not an input column. DuckDB substitutes the aliased expression; this binder does not yet. Repeat the aliased expression in ORDER BY, or order by the alias alone (`ORDER BY w`)."
    )
    _check(
        "SELECT k, rank() OVER (ORDER BY k) AS r FROM t ORDER BY 2",
        "Sort(keys=[r ASC])\n"
        "  Project(exprs=[ColRef(k), ColRef(r)])\n"
        "    PartitionBy(partition=[], order=[k ASC], funcs=[RANK(, offset=0, frame=RANGE[0:0..2:0]) AS r])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )
    _check(
        "SELECT s, k FROM t ORDER BY 2 LIMIT 3",
        "Limit(n=3)\n"
        "  Sort(keys=[k ASC])\n"
        "    Project(exprs=[ColRef(s), ColRef(k)])\n"
        "      Scan(path=\"t.parquet\", type=PARQUET, source_kind=COLUMNAR)\n"
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
