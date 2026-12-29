# =============================================================================
# run_sql: plans libkomira cannot decode, and what only the engine's own
# internals can run
# =============================================================================
#
# Covers: cases of other test_run_sql_* files run through the engine's run_sql
# (sdk_exec, compiled here). Most are here because libkomira's plan decoder
# (plan_wire) refuses their plans: an in-memory scan is refused, a NULL literal
# in arithmetic is refused (PLAN_WIRE_INCOMPARABLE_LITERAL), and last_day over
# make_date nests deeper than the decoder allows (PLAN_WIRE_TOO_DEEP). The
# cases of a SELECT with no FROM are here too; their one-row relation is a
# `range(0, 1)` series binding the plan carries, and test_shell runs FROM-less
# SELECTs through libkomira. The rest of each origin file runs through
# libkomira (//src/sql_shell:sql_linked_tests).
#
# What each test proves, and the file it comes from:
#   * test_select_1_as_n_is_one_int32_row (test_run_sql_no_from): `SELECT 1 AS
#     n` is one batch, one row, one column `n`, INT32, value 1, not NULL.
#   * test_int32_range_bounds_of_a_result_literal (test_run_sql_no_from):
#     2147483647, -1 and -2147483647 are INT32; 2147483648, -2147483648 and
#     -2147483649 are INT64 with their exact values; a literal past BIGINT is
#     refused at bind.
#   * test_a_from_less_expression_and_count (test_run_sql_no_from): `SELECT 7 /
#     2` is the DOUBLE 3.5 and `SELECT count(*)` is the BIGINT 1.
#   * test_a_false_where_gives_no_rows (test_run_sql_no_from): `SELECT 1 AS n
#     WHERE 1 = 0` is a batch of no rows whose column is still the INT32 `n`.
#   * test_a_derived_literal_stays_bigint (test_run_sql_no_from): a literal a
#     derived table holds stays BIGINT and the sum is the BIGINT 5000000001.
#   * test_the_context_runs_on_after_from_less_queries (test_run_sql_no_from):
#     a FROM-less query, a Parquet query and a FROM-less query again on one
#     context.
#   * test_a_multi_batch_in_memory_scan_is_read_whole (test_run_sql_no_from): a
#     scan of an in-memory source of two batches, lowered and run with
#     run_lowered_plan, gives all five rows.
#   * test_an_empty_in_memory_scan_gives_no_rows (test_run_sql_no_from): a
#     source of no batches gives a batch of no rows with the source's schema.
#   * test_a_null_argument_gives_null_and_never_raises (test_run_sql_make_date):
#     NULL in one argument of make_date or make_timestamp beats an invalid
#     value in another, so the column is NULL and nothing raises.
#   * test_column_arguments_out_of_range_fail_at_execute (test_run_sql_make_date):
#     when an argument is a column and a row is invalid, the query fails at
#     execute and the reason holds the function's guard text. It is here
#     whole because libkomira refuses its last call, last_day over make_date,
#     on decode (PLAN_WIRE_TOO_DEEP), where `run_sql` fails it at execute.
#   * test_make_date_staged_cases_that_stay_equal_duckdb_on_one_worker, ..._on_three_workers
#     (test_run_sql_make_date): the staged cases last_day_of_make_date (refused
#     by libkomira at decode: its plan nests too deep) and
#     make_date_null_argument (a NULL literal in arithmetic) answer DuckDB's
#     rows in one batch.
#   * test_set_ops_from_less_cases_equal_duckdb (test_run_sql_set_ops): the
#     cases literals, union_literals and union_scan_vs_literal of
#     tests/set_ops/cases.sql, which read the one-row relation, answer what the
#     pinned DuckDB answers, on one worker and on three.
#   * test_subquery_from_less_case_equals_duckdb (test_run_sql_subquery): the
#     case scalar_select_no_from of tests/subquery/cases.sql, a scalar subquery
#     in a SELECT with no FROM, answers what the pinned DuckDB answers, on one
#     worker and on three.
#
# The make_date table T is the `scalar_fn` corpus's table as the pinned DuckDB
# wrote it to Parquet, registered as `t`; the staged cases are
# `make_date/sql/<case>.sql` with the answer `make_date/duckdb/<case>.tsv`. The
# comparison is by value (rows as a multiset) and not by column name. The
# set_ops and subquery cases are the query text of each directory's cases.sql
# run over the same Parquet files DuckDB wrote.
# =============================================================================

from std.memory import ArcPointer
from std.os import listdir
from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import (
    Field,
    RecordBatch,
    RecordBatchBuilder,
    Schema,
    SchemaBuilder,
)
from containers.slab import Slab
from komira_plan_harness import (
    CanonPolicy,
    compare_canon,
    duckdb_tsv_canon,
    parse_duckdb_tsv,
    render_batch,
)
from lowering.lower import lower
from lowering.lowered_plan import LoweringInputs
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_ir.logical_plan import LogicalPlan
from runtime_paths import data_path, read_data, test_tmpdir
from scan_source.in_memory_source import InMemorySource
from scan_source.source_variant import SourceVariant
from sdk_exec.engine_catalog import register_parquet
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_execute import run_lowered_plan
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_sql import STEP_EXECUTE, run_sql


# =============================================================================
# test_run_sql_no_from
# =============================================================================


def _new_context() raises -> EngineContext:
    return EngineContext(EngineOptions(worker_count=2))


def _run(mut ctx: EngineContext, sql: String) raises -> RecordBatch:
    var out = run_sql(ctx, sql)
    if out.refusal:
        assert_true(
            False,
            "refused at "
            + out.refusal.value().step
            + ": "
            + out.refusal.value().reason
            + " -- "
            + sql,
        )
    assert_equal(len(out.batches), 1)
    return out.batches.pop(0)


def _i64_schema(name: String) -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field(name, ArrowType.INT64, False))
    return sb.build()


def _i64_batch(name: String, values: List[Int]) raises -> RecordBatch:
    var arr = PrimitiveArray[DType.int64].allocate(len(values))
    for i in range(len(values)):
        arr.set(i, Scalar[DType.int64](values[i]))
    var rbb = RecordBatchBuilder()
    rbb.add_column(Column.from_primitive[DType.int64](arr^))
    return rbb.build(_i64_schema(name))


def _expect_int32(ref batch: RecordBatch, col: Int, name: String, want: Int32) raises:
    assert_equal(batch.schema.field_name(col), name)
    assert_true(
        batch.schema.field_arrow_type(col) == ArrowType.INT32,
        "column " + name + " is not INT32",
    )
    assert_false(batch.column_at(col).is_null_at(0))
    assert_equal(batch.column_at(col).as_primitive[DType.int32]().get(0), want)


def _expect_int64(ref batch: RecordBatch, col: Int, name: String, want: Int64) raises:
    assert_equal(batch.schema.field_name(col), name)
    assert_true(
        batch.schema.field_arrow_type(col) == ArrowType.INT64,
        "column " + name + " is not INT64",
    )
    assert_false(batch.column_at(col).is_null_at(0))
    assert_equal(batch.column_at(col).as_primitive[DType.int64]().get(0), want)


def _sum_i64(ref batch: RecordBatch, col: Int) raises -> Int64:
    var total = Int64(0)
    var arr = batch.column_at(col).as_primitive[DType.int64]()
    for r in range(batch.num_rows()):
        total += arr.get(r)
    return total


def test_select_1_as_n_is_one_int32_row() raises:
    var ctx = _new_context()
    var batch = _run(ctx, "SELECT 1 AS n")
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.num_columns(), 1)
    _expect_int32(batch, 0, "n", 1)


def test_int32_range_bounds_of_a_result_literal() raises:
    var ctx = _new_context()
    var batch = _run(
        ctx,
        "select 2147483647 as hi, -1 as neg, -2147483647 as lo,"
        " 2147483648 as past_hi, -2147483648 as int32_min,"
        " -2147483649 as past_lo",
    )
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.num_columns(), 6)
    _expect_int32(batch, 0, "hi", Int32.MAX)
    _expect_int32(batch, 1, "neg", -1)
    _expect_int32(batch, 2, "lo", Int32(-2147483647))
    _expect_int64(batch, 3, "past_hi", Int64(2147483648))
    _expect_int64(batch, 4, "int32_min", Int64(-2147483648))
    _expect_int64(batch, 5, "past_lo", Int64(-2147483649))
    var big = run_sql(ctx, "select 18446744073709551615 as b")
    assert_false(big.ok())
    assert_equal(big.refusal.value().step, "bind")
    assert_true(big.refusal.value().reason.find("past BIGINT").or_else(-1) >= 0)


def test_a_from_less_expression_and_count() raises:
    var ctx = _new_context()
    var half = _run(ctx, "select 7 / 2 as q")
    assert_equal(half.num_rows(), 1)
    assert_true(half.schema.field_arrow_type(0) == ArrowType.FLOAT64)
    assert_equal(half.column_at(0).as_primitive[DType.float64]().get(0), 3.5)
    var count = _run(ctx, "select count(*) as c")
    assert_equal(count.num_rows(), 1)
    _expect_int64(count, 0, "c", 1)


def test_a_false_where_gives_no_rows() raises:
    var ctx = _new_context()
    var batch = _run(ctx, "select 1 as n where 1 = 0")
    assert_equal(batch.num_rows(), 0)
    assert_equal(batch.num_columns(), 1)
    assert_equal(batch.schema.field_name(0), "n")
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT32)


def test_a_derived_literal_stays_bigint() raises:
    var ctx = _new_context()
    var batch = _run(ctx, "select n + 5000000000 as s from (select 1 as n) d")
    assert_equal(batch.num_rows(), 1)
    _expect_int64(batch, 0, "s", Int64(5000000001))


def test_the_context_runs_on_after_from_less_queries() raises:
    var ctx = _new_context()
    var values: List[Int] = [1, 2, 3]
    var path = test_tmpdir() + "/sql_no_from_mixed.parquet"
    var bytes = write_record_batch_to_parquet_bytes(_i64_batch("k", values))
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    register_parquet(ctx, "t", path)
    _expect_int32(_run(ctx, "select 1 as n"), 0, "n", 1)
    var count = _run(ctx, "select count(*) as c from t")
    _expect_int64(count, 0, "c", 3)
    _expect_int32(_run(ctx, "select 2 as n"), 0, "n", 2)


def _run_scan(mut ctx: EngineContext, var src: InMemorySource) raises -> RecordBatch:
    var schema = src.schema()
    var plan = LogicalPlan.scan_from_source(SourceVariant(src^), schema^)
    var inputs = LoweringInputs()
    inputs.add_scan()
    var lowered = lower(plan, ctx.host_profile, inputs)
    assert_equal(len(lowered.params.batches), 1)
    return run_lowered_plan(ctx, lowered^)


def test_a_multi_batch_in_memory_scan_is_read_whole() raises:
    var ctx = _new_context()
    var first: List[Int] = [1, 2]
    var second: List[Int] = [30, 40, 50]
    var batches = Slab[RecordBatch]()
    batches.append(_i64_batch("v", first))
    batches.append(_i64_batch("v", second))
    var batch = _run_scan(ctx, InMemorySource.from_record_batches(batches^))
    assert_equal(batch.num_rows(), 5)
    assert_equal(batch.schema.field_name(0), "v")
    assert_equal(_sum_i64(batch, 0), Int64(123))


def test_an_empty_in_memory_scan_gives_no_rows() raises:
    var ctx = _new_context()
    var src = InMemorySource.from_shared_batches(
        ArcPointer(Slab[RecordBatch]()), _i64_schema("v")
    )
    var batch = _run_scan(ctx, src^)
    assert_equal(batch.num_rows(), 0)
    assert_equal(batch.num_columns(), 1)
    assert_equal(batch.schema.field_name(0), "v")
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT64)




# =============================================================================
# The make_date cases that stay
# =============================================================================


def _make_date_context(workers: Int) raises -> EngineContext:
    var ctx = EngineContext(EngineOptions(worker_count=workers))
    register_parquet(ctx, "t", data_path("make_date/scalar_fn_t.parquet"))
    return ctx^


def _case_names() raises -> List[String]:
    """The cases staged as `sql/<case>.sql`, sorted."""
    var out = List[String]()
    for entry in listdir(data_path("make_date/sql")):
        var f = String(entry)
        if f.endswith(".sql"):
            out.append(String(f[byte = 0 : f.byte_length() - 4]))
    # insertion sort: the listing order is the file system's
    for i in range(1, len(out)):
        var j = i
        while j > 0 and out[j - 1] > out[j]:
            var tmp = out[j - 1]
            out[j - 1] = out[j]
            out[j] = tmp
            j -= 1
    return out^


def _query(name: String) raises -> String:
    """The case's SELECT: its file without the comment lines."""
    var text = read_data("make_date/sql/" + name + ".sql")
    var out = String("")
    for line in text.split("\n"):
        var l = String(line)
        if l.startswith("--") or l == "":
            continue
        out += l + " "
    return out^


def _compare(batch: RecordBatch, tsv: String) raises -> String:
    """"" when `batch` equals the DuckDB answer `tsv` by value (rows as a
    multiset, column names not compared), else the report."""
    var actual = render_batch(batch, CanonPolicy.unordered())
    var header = String("")
    for c in range(batch.num_columns()):
        if c > 0:
            header += "\t"
        header += batch.schema.field_name(c)
    var body_at = tsv.find("\n").or_else(-1)
    if body_at < 0:
        return String("an answer without a header line")
    try:
        var expected = duckdb_tsv_canon(
            parse_duckdb_tsv(
                header + String(tsv[byte = body_at : tsv.byte_length()])
            ),
            actual,
        )
        var report = compare_canon(expected, actual)
        if not report.ok():
            return String(report)
        return String("")
    except e:
        return String(e)


def _staying_make_date_cases() -> List[String]:
    return List[String](["last_day_of_make_date", "make_date_null_argument"])


def _run_staying_make_date_cases(workers: Int) raises:
    var ctx = _make_date_context(workers)
    var names = _staying_make_date_cases()
    var staged = _case_names()
    var problems = String("")
    for i in range(len(names)):
        ref name = names[i]
        var found = False
        for j in range(len(staged)):
            if staged[j] == name:
                found = True
        if not found:
            problems += "\n  " + name + ": not staged"
            continue
        var out = run_sql(ctx, _query(name))
        if out.refusal:
            problems += (
                "\n  " + name + ": refused at " + out.refusal.value().step
                + ": " + out.refusal.value().reason
            )
            continue
        if len(out.batches) != 1:
            problems += "\n  " + name + ": " + String(len(out.batches)) + " batches"
            continue
        var diff = _compare(
            out.batches[0], read_data("make_date/duckdb/" + name + ".tsv")
        )
        if diff != "":
            problems += "\n  " + name + " on " + String(workers) + " workers: " + diff
    assert_equal(problems, String(""))


def test_make_date_staged_cases_that_stay_equal_duckdb_on_one_worker() raises:
    _run_staying_make_date_cases(1)


def test_make_date_staged_cases_that_stay_equal_duckdb_on_three_workers() raises:
    _run_staying_make_date_cases(3)


def _refusal(mut ctx: EngineContext, sql: String, step: String) raises -> String:
    """The reason `sql` is refused at `step`; fails when it is answered or
    refused at another step."""
    var out = run_sql(ctx, sql)
    assert_true(Bool(out.refusal), sql + " was not refused")
    assert_equal(out.refusal.value().step, step, sql)
    assert_equal(len(out.batches), 0, sql)
    return out.refusal.value().reason


def _execute_refusal(mut ctx: EngineContext, call: String, `guard`: String) raises:
    var reason = _refusal(ctx, "SELECT " + call + " FROM t", String(STEP_EXECUTE))
    assert_true(`guard` in reason, call + ": " + reason)


def test_column_arguments_out_of_range_fail_at_execute() raises:
    var ctx = _make_date_context(1)
    # k = 1 gives February 29 of 2023
    _execute_refusal(ctx, "make_date(2023, 2, k + 28)", "make_date: Date out of range")
    # k = 12 gives month 13
    _execute_refusal(ctx, "make_date(yr, k + 1, 1)", "make_date: Date out of range")
    # row k1 reads 24:59:59.999999
    _execute_refusal(
        ctx,
        "make_timestamp(yr, mo, dy, hr + 1, mi, sec)",
        "make_timestamp: Time out of range",
    )
    # row k9 is year 999900, beyond the timestamp range
    _execute_refusal(
        ctx,
        "make_timestamp(yr * 100, mo, dy, 0, 0, 0)",
        "make_timestamp: Date and time not in timestamp range",
    )
    # row k7 reads 61 seconds
    _execute_refusal(
        ctx,
        "make_timestamp(yr, mo, dy, hr, mi, sec + 1)",
        "make_timestamp: Time out of range",
    )
    _execute_refusal(
        ctx,
        "make_timestamp(yr, 13 + k, dy, 0, 0, 0)",
        "make_timestamp: Date out of range",
    )
    # July of year 5881580 has its last day past the DATE range
    _execute_refusal(
        ctx,
        "last_day(make_date(5881580, 7, k % 10 + 1))",
        "last_day: Date out of range",
    )


def test_a_null_argument_gives_null_and_never_raises() raises:
    var ctx = _make_date_context(3)
    var out = run_sql(
        ctx,
        "SELECT k, make_date(NULL, 13, 1), make_date(yr, 13 + k * 0, NULL),"
        " make_timestamp(yr, 13 + k * 0, dy, 25, mi, NULL) FROM t",
    )
    if out.refusal:
        assert_true(False, "refused: " + out.refusal.value().reason)
    assert_equal(len(out.batches), 1)
    ref batch = out.batches[0]
    assert_equal(batch.num_rows(), 13)
    for c in range(1, 4):
        for r in range(13):
            assert_true(batch.column_at(c).is_null_at(r), "column " + String(c) + " row " + String(r))




# =============================================================================
# The set_ops cases that read the one-row relation
# =============================================================================


struct _Case(Copyable, Movable):
    var name: String
    var query: String

    def __init__(out self, var name: String, var query: String):
        self.name = name^
        self.query = query^


def _cases(prefix: String) raises -> List[_Case]:
    """Every `COPY (<query>) TO '<name>.tsv' ...;` line of `prefix`cases.sql."""
    var out = List[_Case]()
    var text = read_data(prefix + "cases.sql")
    for line in text.split("\n"):
        var l = String(line)
        if not l.startswith("COPY ("):
            continue
        var to = l.rfind(") TO '").or_else(-1)
        var tsv = l.rfind(".tsv'").or_else(-1)
        assert_true(to > 0 and tsv > to, "a COPY line of cases.sql: " + l)
        out.append(
            _Case(String(l[byte = to + 6 : tsv]), String(l[byte=6:to]))
        )
    return out^


def _set_ops_with_paths(query: String) raises -> String:
    """`query` with each quoted Parquet file name replaced by its path."""
    var files: List[String] = [
        "ta", "tb", "tn", "te", "tv", "ab", "z0", "zn", "l", "r"
    ]
    var text = query
    for i in range(len(files)):
        var name = files[i] + ".parquet"
        text = text.replace(
            "'" + name + "'", "'" + data_path("set_ops/" + name) + "'"
        )
    return text^


def _subquery_with_paths(query: String) raises -> String:
    """The query with each table file name replaced by its path."""
    var text = query
    var files: List[String] = ["t", "u", "nn", "e"]
    for i in range(len(files)):
        var name = files[i] + ".parquet"
        text = text.replace(
            "'" + name + "'", "'" + data_path("subquery/" + name) + "'"
        )
    return text^


def _check(
    prefix: String,
    name: String,
    workers: Int,
    cases: List[_Case],
    mut problems: List[String],
) raises:
    var label = name + " on " + String(workers) + " workers"
    var query = String("")
    for i in range(len(cases)):
        if cases[i].name == name:
            query = cases[i].query
    if query == "":
        problems.append(label + ": cases.sql holds no case " + name)
        return
    if prefix == "set_ops/":
        query = _set_ops_with_paths(query)
    else:
        query = _subquery_with_paths(query)
    var ctx = EngineContext(EngineOptions(worker_count=workers))
    var out = run_sql(ctx, query)
    if out.refusal:
        problems.append(
            label + ": refused at " + out.refusal.value().step + ": "
            + out.refusal.value().reason
        )
        return
    if len(out.batches) != 1:
        problems.append(label + ": " + String(len(out.batches)) + " batches")
        return
    var actual = render_batch(out.batches[0], CanonPolicy.unordered())
    try:
        var expected = duckdb_tsv_canon(
            parse_duckdb_tsv(read_data(prefix + name + ".tsv")), actual
        )
        var report = compare_canon(expected, actual)
        if not report.ok():
            problems.append(label + ": " + String(report))
    except e:
        problems.append(label + ": " + String(e))


def _check_all(prefix: String, names: List[String]) raises:
    var problems = List[String]()
    var cases = _cases(prefix)
    for i in range(len(names)):
        _check(prefix, names[i], 1, cases, problems)
        _check(prefix, names[i], 3, cases, problems)
    var text = String("")
    for i in range(len(problems)):
        text += "\n  " + problems[i]
    assert_equal(len(problems), 0, text)


def test_set_ops_from_less_cases_equal_duckdb() raises:
    _check_all(
        "set_ops/",
        List[String](["literals", "union_literals", "union_scan_vs_literal"]),
    )


def test_subquery_from_less_case_equals_duckdb() raises:
    _check_all("subquery/", List[String](["scalar_select_no_from"]))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
