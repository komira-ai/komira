"""The checks that run the engine in the test's own process: the WHERE texts of
where.tsv through `run_sql` (bound against `sql_run`'s own catalog, the plan run
by sdk_exec's `run_plan_with`), and the lowered plan of the constants a comparison
folds. The tests are separate files so the farm runs them as separate
actions."""

from std.testing import assert_equal, assert_true

from komira_decimal_compare_conformance.answers import (
    Answer,
    assert_no_problems,
    judge,
    read_answer,
    rows_of,
    where_query,
)
from lowering.render import render_lowered_plan
from optimizer.optimizer_config import OptimizerConfig
from optimizer.optimizer_driver import optimize
from optimizer.optimizer_scalar_deps import ScalarDepTable
from parquet_footers.parquet_footers import ParquetFooters
from plan_expr.scalar_value import ScalarValue
from runtime_paths import data_path
from scalar_arithmetic.decimal_arith import I128
from sdk_exec.engine_lower import lower_for_context
from sdk_exec.engine_options import EngineOptions
from sql.sql_binder import bind_statement
from sql.sql_parser import parse_sql
from sql.sql_token import tokenize
from sql_run.sql_run import SqlEngine, register_parquet, run_sql


def _new_context(table: String) raises -> SqlEngine:
    """A context with the Parquet file `<table>.parquet` registered as
    `table`."""
    var ctx = SqlEngine(EngineOptions(worker_count=2))
    register_parquet(ctx, table, data_path(table + ".parquet"))
    return ctx^


def _ask(mut ctx: SqlEngine, where_text: String) -> Answer:
    var outcome = run_sql(ctx, where_query("t", where_text))
    if outcome.refusal:
        ref refusal = outcome.refusal.value()
        return Answer.refused(refusal.step + ": " + refusal.reason)
    try:
        return read_answer(outcome.batches[0])
    except e:
        return Answer.failed("unreadable answer: " + String(e))


def check_where_texts() raises:
    var rows = rows_of("where.tsv")
    assert_true(len(rows) >= 25, "where.tsv holds too few predicates")
    var ctx = _new_context("t")
    var problems = List[String]()
    for r in range(len(rows)):
        ref cells = rows[r]
        assert_equal(len(cells), 4)
        judge(
            cells[1],
            _ask(ctx, cells[1]),
            Int(atol(cells[2])),
            Int(atol(cells[3])),
            0,
            problems,
        )
    assert_no_problems(problems)


def _lowered_plan(mut ctx: SqlEngine, where_text: String) raises -> String:
    """The plan `select count(*) from t where <where_text>` lowers to, as the
    text the plan render prints."""
    ctx.engine.begin_query()
    ctx.footers = ParquetFooters()
    var stmt = parse_sql(
        tokenize("select count(*) from t where " + where_text)
    )
    var bound = bind_statement(stmt, ctx.catalog, ctx.footers)
    var plan = bound.take_plan()
    var deps = ScalarDepTable()
    var optimized = optimize(plan^, OptimizerConfig(), deps)
    var lowered = lower_for_context(optimized, ctx.engine)
    return render_lowered_plan(lowered)


def _filter_of(plan: String) -> String:
    """The `filter=` text of the plan's source line, or the whole plan."""
    var at = plan.find("filter=").or_else(-1)
    if at < 0:
        return plan
    var end = plan.find("\n", at).or_else(-1)
    if end < 0:
        end = plan.byte_length()
    return String(plan[byte=at:end])


def _decimal_literal(value: String, type_name: String) raises -> String:
    """`ScalarValue`'s text for the decimal DuckDB prints as `value` (exactly
    its scale's digits) with the type `type_name`: the unscaled integer split
    into its high and low 64-bit words."""
    var negative = value.startswith("-")
    var n = I128(0)
    for b in value.as_bytes():
        if b >= UInt8(ord("0")) and b <= UInt8(ord("9")):
            n = n * I128(10) + I128(Int(b - UInt8(ord("0"))))
    if negative:
        n = -n
    var pair = _scale_of(type_name).replace(" ", "").split(",")
    return String(
        ScalarValue.decimal128_i128(n, Int(atol(pair[0])), Int(atol(pair[1])))
    )


def _scale_of(type_name: String) raises -> String:
    """`DECIMAL(w,s)` -> `w,s`."""
    var open = type_name.find("(").or_else(-1)
    var close = type_name.find(")").or_else(-1)
    assert_true(
        open >= 0 and close > open, type_name + " is not a DECIMAL(w,s) type"
    )
    return String(type_name[byte = open + 1 : close])


def check_folded_constants() raises:
    var rows = rows_of("types.tsv")
    assert_true(len(rows) >= 15, "types.tsv holds too few constants")
    var ctx = _new_context("t")
    var problems = List[String]()
    for r in range(len(rows)):
        ref cells = rows[r]
        assert_equal(len(cells), 4)
        var expr = cells[1]
        var type_name = cells[2]
        var want = _decimal_literal(cells[3], type_name)
        try:
            var plan = _lowered_plan(ctx, "a = " + expr)
            if plan.find(want).or_else(-1) < 0:
                problems.append(
                    expr
                    + ": DuckDB gives "
                    + type_name
                    + " "
                    + cells[3]
                    + ", so the plan should hold "
                    + want
                    + "; it is: "
                    + _filter_of(plan)
                )
        except e:
            problems.append(expr + ": " + String(e))
    assert_no_problems(problems)


def check_fold_refusals() raises:
    """Each constant of errors.tsv that DuckDB cannot fold (an overflow, or a
    scale past 38) is refused where it faces a DECIMAL column; the others fold
    as they did."""
    var rows = rows_of("errors.tsv")
    assert_true(len(rows) >= 6, "errors.tsv holds too few constants")
    var ctx = _new_context("t")
    var problems = List[String]()
    var refused = 0
    for r in range(len(rows)):
        ref cells = rows[r]
        assert_equal(len(cells), 3)
        var expr = cells[1]
        var duckdb_raises = cells[2] == "true"
        var komira_raises = False
        var message = String("")
        try:
            _ = _lowered_plan(ctx, "a = " + expr)
        except e:
            komira_raises = True
            message = String(e)
        if duckdb_raises:
            refused += 1
            if not komira_raises:
                problems.append(
                    expr + ": DuckDB raises an error, komira folds it"
                )
            elif (
                message.find("DECIMAL(").or_else(-1) < 0
                and message.find("scale").or_else(-1) < 0
                and message.find("INT").or_else(-1) < 0
                and message.find("Overflow").or_else(-1) < 0
            ):
                problems.append(
                    expr
                    + ": DuckDB raises an error, komira's message names no"
                    " DECIMAL or INT type or scale: "
                    + message
                )
        elif komira_raises:
            problems.append(
                expr + ": DuckDB folds it, komira raises: " + message
            )
    assert_true(refused >= 5, "errors.tsv holds too few raising constants")
    assert_no_problems(problems)


def check_q6_bounds() raises:
    var ctx = _new_context("t")
    var plan = _lowered_plan(
        ctx,
        "a >= 0.06 - 0.01 and a <= 0.06 + 0.01 and b < 24",
    )
    # 0.06 - 0.01 and 0.06 + 0.01 are DECIMAL(4, 2) in DuckDB: 0.05 and 0.07.
    assert_true(
        plan.find("ScalarValue(decimal128(4,2), hi=0, lo=5)").or_else(-1) >= 0,
        "the lower bound is not the DECIMAL(4,2) 0.05: " + _filter_of(plan),
    )
    assert_true(
        plan.find("ScalarValue(decimal128(4,2), hi=0, lo=7)").or_else(-1) >= 0,
        "the upper bound is not the DECIMAL(4,2) 0.07: " + _filter_of(plan),
    )
    assert_true(
        plan.find("float64").or_else(-1) < 0,
        "the plan still holds a float literal: " + _filter_of(plan),
    )
