# =============================================================================
# sql_run beside run_plan: SQL text bound here and the plan door, side by side
# =============================================================================
#
# Covers: the SQL door of sql_run (`SqlEngine`, `run_sql`, `register_parquet`,
# `register_iceberg_table`) held against sdk_exec's plan door
# (`run_plan`, `run_plan_write`). Each statement is bound against the
# SqlEngine's own catalog and footers and its plan is run by sdk_exec's
# run_plan_with on the SqlEngine's context. Here are: run_sql beside run_plan
# and the statements_parsed count of each; a statement the parser refuses; the
# registration of an Iceberg table on the catalog; the scalar_fn conformance
# cases of codec_refused.tsv, whose plans cannot travel to libkomira, run
# through run_sql; and SQL COPY's partition tree, and its CSV options, beside
# a plan's.
#
# What each test proves:
#   * test_run_plan_answers_what_run_sql_answers: a filter with a sort and an
#     aggregate over a three-row Parquet file give the rows `run_sql` gives,
#     the fresh context's `statements_parsed` stays 0 and the SQL door's goes
#     up by one per query. Catches a `run_plan` that goes through the SQL door
#     and one that needs the table registered.
#   * test_a_refused_statement_is_counted: a statement the parser refuses
#     still counts as parsed, and a plan run after it counts on neither the
#     SqlEngine nor its engine context.
#   * test_an_iceberg_table_has_its_schema_and_no_rows: a registered table with
#     no snapshot answers its three columns in schema order with their types
#     and no row, under a projection, a filter and count(*), and an
#     `iceberg_scan` of its directory answers the same.
#   * test_iceberg_registration_refusals_register_nothing: an unknown table, an
#     s3 location and a file URI with a host are refused by exact message and
#     add no name to the catalog; allow_moved_paths reaches the binding.
#   * test_the_cases_the_codec_refuses_answer_as_their_line_says: each case
#     of komira_sql_conformance's codec_refused.tsv (the scalar_fn cases whose
#     plan cannot travel to libkomira) runs through run_sql over the corpus's
#     tables T and E and ends as its line says, compared with DuckDB's answer
#     as the function coverage table compares it; the failure names each case
#     that does not.
#   * test_the_shells_gap_cases_end_as_the_lists_hold: each case of
#     src/sql_shell/tests/corpus_gaps.tsv (the corpus cases the shell cannot
#     run, because their plan does not travel to libkomira) runs through
#     run_sql over its corpus's tables, its answer written as the corpus
#     writes DuckDB's (komira_corpus_answer); its line is exactly the line
#     the corpus's refusals.tsv or differences.tsv holds for it, or a line of
#     neither when it answers as DuckDB, under the host's rule; the failure
#     names each case that does not, with the line to change. Catches an
#     engine change to the answer of a case no other test runs, and a gap
#     line naming no case of the corpus.
#   * test_a_plan_writes_the_bytes_copy_writes: a plan's partition tree and SQL
#     COPY's hold the same files with the same bytes.
#   * test_a_plan_writes_the_csv_dialect_copy_writes: a plan whose target
#     carries CSV options (one file, and a partitioned tree) writes the bytes
#     SQL COPY writes with the same options, not DuckDB's default dialect.
from std.collections import Dict
from std.os import listdir, makedirs
from std.os.path import isdir
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.csv_write_dialect import make_csv_write_dialect
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from arrow.write_target import (
    WCOMP_GZIP,
    WCOMP_UNCOMPRESSED,
    WFMT_CSV,
    WriteTarget,
)
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from iceberg_catalog import StorageBasedCatalog
from komira_corpus_answer import (
    AnswerRule,
    answer_difference,
    answer_text_of_batches,
    is_reference_host,
    listed_difference_holds,
)
from komira_sql_conformance.function_coverage import (
    answer_outcome,
    case_from_text,
    read_codec_refused,
)
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_ir.logical_plan import LogicalPlan
from plan_wire import plan_envelope_from_bytes, plan_to_bytes_with_write_target
from runtime_paths import data_path, read_data, test_tmpdir
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import run_plan, run_plan_write
from sql.sql_frontend import plan_from_sql
from sql_run.sql_run import (
    STEP_PARSE,
    SqlEngine,
    SqlOutcome,
    register_iceberg_table,
    register_parquet,
    run_sql,
)

comptime _SALES = (
    "id,amount,year,month,region\n"
    "1,120,2027,1,east\n"
    "2,40,2027,2,west\n"
    "3,75,2028,1,east\n"
    "4,200,2027,1,west\n"
    "5,10,2028,1,east\n"
)

comptime _ICEBERG_METADATA: String = (
    '{\n'
    '  "format-version": 2,\n'
    '  "table-uuid": "7d3c2f6e-0000-4000-8000-000000000002",\n'
    '  "location": "file:///warehouse/db/orders",\n'
    '  "last-sequence-number": 0,\n'
    '  "last-updated-ms": 1790000000000,\n'
    '  "last-column-id": 3,\n'
    '  "current-schema-id": 0,\n'
    '  "schemas": [{"type": "struct", "schema-id": 0, "fields": [\n'
    '    {"id": 1, "name": "id", "required": true, "type": "long"},\n'
    '    {"id": 2, "name": "name", "required": false, "type": "string"},\n'
    '    {"id": 3, "name": "amount", "required": false, "type": "double"}]}],\n'
    '  "default-spec-id": 0,\n'
    '  "partition-specs": [{"spec-id": 0, "fields": []}],\n'
    '  "last-partition-id": 999,\n'
    '  "default-sort-order-id": 0,\n'
    '  "sort-orders": [{"order-id": 0, "fields": []}],\n'
    '  "properties": {},\n'
    '  "current-snapshot-id": -1,\n'
    '  "snapshots": [],\n'
    '  "snapshot-log": [],\n'
    '  "metadata-log": []\n'
    '}\n'
)


def _options() -> EngineOptions:
    return EngineOptions(worker_count=2)


def _three_row_parquet(path: String) raises -> String:
    """A Parquet file at `path` of one INT64 column `k` holding 1, 2 and 3."""
    var arr = PrimitiveArray[DType.int64].allocate(3)
    for i in range(3):
        arr.set(i, Scalar[DType.int64](i + 1))
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    var rbb = RecordBatchBuilder()
    rbb.add_column(Column.from_primitive[DType.int64](arr^))
    var bytes = write_record_batch_to_parquet_bytes(rbb.build(sb.build()))
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    return path


def _plan(ctx: SqlEngine, sql: String) raises -> LogicalPlan:
    return plan_from_sql(sql, ctx.catalog, ctx.footers)


def _i64_rows(outcome: SqlOutcome) raises -> List[List[Int64]]:
    """Every row of `outcome` as its INT64 values; raises on a refusal."""
    if outcome.refusal:
        ref r = outcome.refusal.value()
        raise Error("refused at " + r.step + ": " + r.reason)
    var rows = List[List[Int64]]()
    for b in range(len(outcome.batches)):
        ref batch = outcome.batches[b]
        for i in range(batch.num_rows()):
            var row = List[Int64]()
            for c in range(batch.num_columns()):
                row.append(batch.column_at(c).as_primitive[DType.int64]().get(i))
            rows.append(row^)
    return rows^


def _assert_rows(got: List[List[Int64]], want: List[List[Int64]]) raises:
    assert_equal(len(got), len(want))
    for r in range(len(want)):
        assert_equal(len(got[r]), len(want[r]))
        for c in range(len(want[r])):
            assert_equal(got[r][c], want[r][c])


def _dir(name: String) raises -> String:
    """A directory of its own under the scratch directory, made."""
    var dir = test_tmpdir() + "/run_plan_" + name
    makedirs(dir, exist_ok=True)
    return dir^


def _write_text(path: String, text: String) raises:
    var fh = open(path, "w")
    fh.write(text)
    fh^.close()


def _answer(mut ctx: EngineContext, var plan: LogicalPlan) raises -> RecordBatch:
    """The one batch `run_plan` answers; raises on a refusal."""
    var out = run_plan(ctx, plan^)
    if out.refusal:
        ref r = out.refusal.value()
        raise Error("refused at " + r.step + ": " + r.reason)
    assert_equal(len(out.batches), 1)
    return out.batches.pop(0)


def _ints(ref batch: RecordBatch, col: Int) raises -> List[Int]:
    var r = List[Int]()
    var a = batch.column_at(col).as_primitive[DType.int64]()
    for i in range(batch.num_rows()):
        r.append(Int(a.get(i)))
    return r^


def _expect_ints(got: List[Int], want: List[Int], what: String) raises:
    assert_equal(len(got), len(want), what + ": row count")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": row " + String(i))


# ---------------------------------------------------------------------------
# The SQL door beside the plan door
# ---------------------------------------------------------------------------


def test_run_plan_answers_what_run_sql_answers() raises:
    var authoring = SqlEngine(_options())
    register_parquet(
        authoring, "three", _three_row_parquet(test_tmpdir() + "/run_plan_three.parquet")
    )
    var fresh = EngineContext(_options())
    var queries = List[String]()
    queries.append(String("select k from three where k >= 2 order by k desc"))
    queries.append(
        String("select count(*) as n, min(k) as lo, max(k) as hi from three")
    )
    for i in range(len(queries)):
        var by_plan = _i64_rows(run_plan(fresh, _plan(authoring, queries[i])))
        var by_sql = _i64_rows(run_sql(authoring, queries[i]))
        _assert_rows(by_plan, by_sql)
        assert_equal(fresh.statements_parsed, 0)
        assert_equal(authoring.statements_parsed, i + 1)
    var sorted = _i64_rows(run_plan(fresh, _plan(authoring, queries[0])))
    assert_equal(len(sorted), 2)
    assert_equal(sorted[0][0], Int64(3))
    assert_equal(sorted[1][0], Int64(2))
    var agg = _i64_rows(run_plan(fresh, _plan(authoring, queries[1])))
    assert_equal(len(agg), 1)
    assert_equal(agg[0][0], Int64(3))
    assert_equal(agg[0][1], Int64(1))
    assert_equal(agg[0][2], Int64(3))


def test_a_refused_statement_is_counted() raises:
    var ctx = SqlEngine(_options())
    var refused = run_sql(ctx, String("selec 1"))
    assert_true(not refused.ok(), "a misspelt statement ran")
    assert_equal(refused.refusal.value().step, String(STEP_PARSE))
    assert_equal(ctx.statements_parsed, 1)
    register_parquet(
        ctx, "three", _three_row_parquet(test_tmpdir() + "/run_plan_counted.parquet")
    )
    assert_equal(len(_i64_rows(run_plan(ctx.engine, _plan(ctx, String("select k from three"))))), 3)
    assert_equal(ctx.statements_parsed, 1)
    assert_equal(ctx.engine.statements_parsed, 0)


# ---------------------------------------------------------------------------
# Registered tables
# ---------------------------------------------------------------------------


def _iceberg_table(name: String) raises -> String:
    """A table directory with metadata of format version 2, three columns (id
    BIGINT, name VARCHAR, amount DOUBLE) and no snapshot; its path."""
    var dir = _dir("ice_" + name)
    makedirs(dir + "/metadata", exist_ok=True)
    _write_text(dir + "/metadata/v1.metadata.json", String(_ICEBERG_METADATA))
    _write_text(dir + "/metadata/version-hint.text", "1")
    return dir^


def _expect_orders_schema(ref batch: RecordBatch) raises:
    ref schema = batch.schema
    assert_equal(schema.num_columns(), 3)
    assert_equal(schema.field_name(0), "id")
    assert_equal(schema.field_name(1), "name")
    assert_equal(schema.field_name(2), "amount")
    assert_true(schema.field_arrow_type(0) == ArrowType.INT64)
    assert_true(schema.field_arrow_type(1) == ArrowType.STRING)
    assert_true(schema.field_arrow_type(2) == ArrowType.FLOAT64)


def test_an_iceberg_table_has_its_schema_and_no_rows() raises:
    var dir = _iceberg_table("schema")
    var catalog = StorageBasedCatalog()
    catalog.register("db", "bare", dir + "/metadata/v1.metadata.json")
    catalog.register("db", "uri", "file://" + dir + "/metadata/v1.metadata.json")
    var authoring = SqlEngine(_options())
    _register_iceberg(authoring, "Orders", catalog, "db", "bare")
    _register_iceberg(authoring, "orders_uri", catalog, "db", "uri")
    assert_true(authoring.catalog.has("orders"))
    assert_equal(len(authoring.engine.tables), 0)
    var fresh = EngineContext(_options())
    var full = _answer(fresh, _plan(authoring, "select * from orders"))
    assert_equal(full.num_rows(), 0)
    _expect_orders_schema(full)
    var cut = _answer(
        fresh,
        _plan(
            authoring,
            "select name, id from ORDERS where id > 5 order by id",
        ),
    )
    assert_equal(cut.num_rows(), 0)
    assert_equal(cut.schema.num_columns(), 2)
    assert_equal(cut.schema.field_name(0), "name")
    assert_equal(cut.schema.field_name(1), "id")
    var counted = _answer(
        fresh,
        _plan(authoring, "select count(*) from orders_uri where amount < 1.5"),
    )
    _expect_ints(_ints(counted, 0), [0], "count")
    var scanned = _answer(
        fresh,
        _plan(authoring, "select * from iceberg_scan('" + dir + "')"),
    )
    assert_equal(scanned.num_rows(), 0)
    _expect_orders_schema(scanned)


comptime _RT = BlockingRuntime[NoopSink]


def _register_iceberg(
    mut sql: SqlEngine,
    name: String,
    mut catalog: StorageBasedCatalog,
    namespace: String,
    table: String,
    allow_moved_paths: Bool = False,
) raises:
    """`register_iceberg_table` on the reactor of a runtime of the call."""
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    register_iceberg_table[_RT, StorageBasedCatalog](
        sql, name, catalog, reactor, namespace, table, allow_moved_paths
    )


def _registration_error(
    mut ctx: SqlEngine, mut catalog: StorageBasedCatalog, table: String
) raises -> String:
    try:
        _register_iceberg(ctx, table, catalog, "db", table)
    except e:
        return String(e)
    assert_true(False, "registration of " + table + " was accepted")
    return String("")


def test_iceberg_registration_refusals_register_nothing() raises:
    var dir = _iceberg_table("registration")
    var catalog = StorageBasedCatalog()
    catalog.register("db", "t", dir + "/metadata/v1.metadata.json")
    catalog.register(
        "db", "remote", "s3://bucket/db/remote/metadata/v1.metadata.json"
    )
    catalog.register("db", "host", "file://example/db/host/v1.metadata.json")
    var ctx = SqlEngine(_options())
    _register_iceberg(ctx, "plain", catalog, "db", "t")
    _register_iceberg(ctx, "moved", catalog, "db", "t", True)
    assert_false(
        ctx.catalog.table_of("plain").source.binding_ref().params.get_bool(
            String("allow_moved_paths")
        )
    )
    assert_true(
        ctx.catalog.table_of("moved").source.binding_ref().params.get_bool(
            String("allow_moved_paths")
        )
    )
    assert_equal(
        _registration_error(ctx, catalog, "nope"),
        "IcebergCatalogError: no table registered for 'db.nope'"
        " (StorageBasedCatalog)",
    )
    assert_equal(
        _registration_error(ctx, catalog, "remote"),
        "ICEBERG_PATH_UNSUPPORTED:"
        " 's3://bucket/db/remote/metadata/v1.metadata.json' has the scheme"
        " 's3'; only local files (a bare path or a file: URI) are read",
    )
    assert_equal(
        _registration_error(ctx, catalog, "host"),
        "ICEBERG_PATH_UNSUPPORTED: 'file://example/db/host/v1.metadata.json'"
        " names a host; only local files are read",
    )
    assert_false(ctx.catalog.has("nope"))
    assert_false(ctx.catalog.has("remote"))
    assert_false(ctx.catalog.has("host"))


# ---------------------------------------------------------------------------
# Cases through run_sql
# ---------------------------------------------------------------------------


def _sql_outcome(mut ctx: SqlEngine, sql: String, tsv: String, ordered: Bool) -> String:
    """How one case ends through run_sql, in the words of the function
    coverage table: `refused_<step>`, `batches_<n>`, or `answer_outcome`'s."""
    var out = run_sql(ctx, sql)
    if out.refusal:
        return String("refused_") + out.refusal.value().step
    if len(out.batches) != 1:
        return String("batches_") + String(len(out.batches))
    return answer_outcome(out.batches[0], tsv, ordered)


def test_the_cases_the_codec_refuses_answer_as_their_line_says() raises:
    var listed = read_codec_refused(read_data("codec_refused.tsv"))
    assert_true(len(listed) > 0, "codec_refused.tsv lists the cases the codec refuses")
    var ctx = SqlEngine(_options())
    register_parquet(ctx, "t", data_path("scalar_fn_t.parquet"))
    register_parquet(ctx, "e", data_path("scalar_fn_e.parquet"))
    var wrong = String("")
    for i in range(len(listed)):
        var name = listed[i].case_name
        var staged = case_from_text(
            name, read_data("scalar_fn/" + name + ".sql"), read_data("scalar_fn/" + name + ".tsv")
        )
        var outcome = _sql_outcome(ctx, staged.sql, staged.tsv, staged.ordered)
        if outcome != listed[i].outcome:
            wrong += "\n  " + name + ": run_sql " + outcome + ", the line " + listed[i].outcome
    if wrong.byte_length() > 0:
        assert_true(False, "codec_refused.tsv's outcomes are not run_sql's:" + wrong)


# ---------------------------------------------------------------------------
# The shell's gap cases through run_sql
# ---------------------------------------------------------------------------

comptime _REFUSALS = "refusals.tsv"
comptime _DIFFERENCES = "differences.tsv"
comptime _GAPS = "corpus_gaps.tsv"


def _corpus_list(file: String) raises -> Dict[String, String]:
    """A list of the corpus (`<corpus>/<case>` TAB its text, `#` comment
    lines): case to text, in the file's order. A line with no TAB, an empty
    text and a case listed twice are refused."""
    var out = Dict[String, String]()
    for line in read_data(file).split("\n"):
        var l = String(line)
        if l == "" or l.startswith("#"):
            continue
        var tab = l.find("\t").or_else(-1)
        if tab <= 0 or tab == l.byte_length() - 1:
            raise Error(file + ": not `<corpus>/<case>` TAB a text: " + l)
        var key = String(l[byte = 0 : tab])
        if key in out:
            raise Error(file + ": " + key + " is listed twice")
        out[key] = String(l[byte = tab + 1 : l.byte_length()])
    return out^


def _query_of(text: String) -> String:
    """A case's query: its lines but the comment lines, trimmed, joined with
    a space (the corpus runners' rule)."""
    var out = String("")
    for line in text.split("\n"):
        var l = String(String(line).strip())
        if l == "" or l.startswith("--"):
            continue
        if out != "":
            out += " "
        out += l
    return out^


struct _ListLine(Movable):
    """What run_sql did with a case, as a line of the corpus's lists: the
    file (empty for an answer alike DuckDB's under the host's rule,
    `unwritable` for an answer the corpus spelling cannot write) and the
    text. `folded` is an answer alike DuckDB's under the host's rule that is
    not equal to it byte for byte (never on the reference host)."""

    var file: String
    var line: String
    var folded: Bool

    def __init__(out self, var file: String, var line: String, folded: Bool = False):
        self.file = file^
        self.line = line^
        self.folded = folded

    def says(self) -> String:
        """What run_sql did, in a few words, for a problem line."""
        if self.file == _REFUSALS:
            return "refuses it: " + self.line
        if self.file == _DIFFERENCES:
            return "answers it, differing: " + self.line
        if self.file == "":
            return "answers it as DuckDB"
        return "gives an answer the corpus spelling cannot write: " + self.line


def _run_sql_line(mut ctx: SqlEngine, query: String, ordered: Bool, want: String, rule: AnswerRule) raises -> _ListLine:
    """The case through `run_sql`, as its line of the corpus's lists."""
    var out = run_sql(ctx, query)
    if out.refusal:
        ref r = out.refusal.value()
        var reason = r.reason
        if r.position:
            reason += " at " + String(r.position.value())
        return _ListLine(String(_REFUSALS), r.step + ": " + reason)
    var corpus_text: String
    try:
        corpus_text = answer_text_of_batches(out.batches, not ordered)
    except e:
        return _ListLine(String("unwritable"), String(e))
    var d = answer_difference(corpus_text, want, rule)
    if d:
        return _ListLine(String(_DIFFERENCES), d.value())
    return _ListLine(String(""), String(""), Bool(answer_difference(corpus_text, want)))


def _held_problem(
    name: String,
    got: _ListLine,
    refusals: Dict[String, String],
    differences: Dict[String, String],
    rule: AnswerRule,
) raises -> Optional[String]:
    """`got` against the lines the corpus's lists hold for `name`: exactly
    its line, in its file, and no other, under the host's `rule`; none when
    it holds, else the problem with the line to change."""
    var listed = List[String]()
    var held = False
    var r = refusals.get(name)
    if r:
        listed.append(String(_REFUSALS) + " lists " + r.value())
        held = got.file == _REFUSALS and got.line == r.value()
    var d = differences.get(name)
    if d:
        listed.append(String(_DIFFERENCES) + " lists " + d.value())
        # Off the reference host a listed case whose answer is alike DuckDB's
        # only under the host's rule holds, and so does one whose listed row
        # line the rule makes alike: the listed line is the reference host's.
        held = got.folded or (
            (got.file == _DIFFERENCES or got.file == "")
            and listed_difference_holds(got.line, d.value(), rule)
        )
    if len(listed) > 1:
        held = False
    elif len(listed) == 0:
        held = got.file == ""
    if held:
        return None
    var holds = String("no list holds it")
    if len(listed) > 0:
        holds = listed[0]
        for i in range(1, len(listed)):
            holds += "; " + listed[i]
    var change = String("")
    if got.file == _REFUSALS or got.file == _DIFFERENCES:
        change = " (" + got.file + ": + " + name + "\t" + got.line + ")"
    return name + ": run_sql " + got.says() + "; " + holds + change


def test_the_shells_gap_cases_end_as_the_lists_hold() raises:
    var gaps = _corpus_list(_GAPS)
    var refusals = _corpus_list(_REFUSALS)
    var differences = _corpus_list(_DIFFERENCES)
    assert_true(len(gaps) > 0, "corpus_gaps.tsv lists the cases the shell cannot run")
    var problems = String("")
    var held = 0
    for entry in gaps.items():
        var name = entry.key
        var corpus = String(name.split("/")[0])
        var file = "cases/" + name + ".sql"
        var known = False
        for e in listdir(data_path("cases/" + corpus)):
            if corpus + "/" + String(e) == name + ".sql":
                known = True
        if not known:
            problems += "\n  " + name + ": " + _GAPS + " lists it, and the corpus has no such case"
            continue
        var ctx = SqlEngine(_options())
        for t in listdir(data_path("tables/" + corpus)):
            var table = String(t)
            if table.endswith(".parquet"):
                register_parquet(
                    ctx,
                    String(table[byte = 0 : table.byte_length() - 8]),
                    data_path("tables/" + corpus + "/" + table),
                )
        var text = read_data(file)
        var query = _query_of(text)
        var rule = AnswerRule.of_case(query, is_reference_host())
        var got = _run_sql_line(
            ctx, query, text.startswith("-- order: query\n"), read_data("cases/" + name + ".tsv"), rule
        )
        var problem = _held_problem(name, got, refusals, differences, rule)
        if problem:
            problems += "\n  " + problem.value()
        else:
            held += 1
    if problems.byte_length() > 0:
        assert_true(False, "the shell's gap cases do not end as the corpus's lists hold:" + problems)
    assert_equal(held, len(gaps))


# ---------------------------------------------------------------------------
# Writes
# ---------------------------------------------------------------------------


def _sales_dir(name: String) raises -> String:
    var d = test_tmpdir() + "/run_plan_" + name
    makedirs(d, exist_ok=True)
    with open(d + "/sales.csv", "w") as f:
        f.write(_SALES)
    return d^


def _sales(d: String) -> String:
    return "read_csv('" + d + "/sales.csv')"


def _tree(root: String, prefix: String, mut out: List[String]) raises:
    var names = listdir(root)
    for i in range(len(names)):
        var path = root + "/" + names[i]
        if isdir(path):
            _tree(path, prefix + names[i] + "/", out)
        else:
            out.append(prefix + names[i])


def _files(root: String) raises -> String:
    """Every file under `root`, relative to it, sorted, one per line."""
    var out = List[String]()
    _tree(root, String(""), out)
    sort(out)
    var s = String("")
    for i in range(len(out)):
        s += out[i] + "\n"
    return s^


def _read(path: String) raises -> List[UInt8]:
    var fh = open(path, "r")
    var bytes = fh.read_bytes()
    fh^.close()
    return bytes^


def _envelope(
    ctx: SqlEngine, sql: String, target: WriteTarget
) raises -> List[UInt8]:
    """The write envelope of `sql`, bound on `ctx`, to `target`."""
    return plan_to_bytes_with_write_target(
        plan_from_sql(sql, ctx.catalog, ctx.footers), target
    )


def _run(mut ctx: EngineContext, var bytes: List[UInt8]) raises -> SqlOutcome:
    """Decode the write envelope `bytes` and run it with `run_plan_write`."""
    var decoded = plan_envelope_from_bytes(bytes^)
    var target = decoded.write_target.value().copy()
    return run_plan_write(ctx, decoded.take_plan(), target)


def _count(var outcome: SqlOutcome) raises -> Int:
    if outcome.refusal:
        ref r = outcome.refusal.value()
        raise Error("refused at " + r.step + ": " + r.reason)
    assert_equal(len(outcome.batches), 1)
    ref batch = outcome.batches[0]
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.schema.field_name(0), "Count")
    return Int(batch.column_at(0).as_primitive[DType.int64]().get(0))


def test_a_plan_writes_the_bytes_copy_writes() raises:
    var ctx = SqlEngine(_options())
    var d = _sales_dir("bytes")
    var query = "SELECT id, region FROM " + _sales(d) + " ORDER BY id"
    var bytes = _envelope(
        ctx,
        query,
        WriteTarget(d + "/by_plan", WFMT_CSV, WCOMP_GZIP, [String("region")]),
    )
    assert_equal(_count(_run(ctx.engine, bytes^)), 5)
    var by_sql = run_sql(
        ctx,
        "COPY (" + query + ") TO '" + d
        + "/by_sql' (FORMAT csv, COMPRESSION gzip, PARTITION_BY (region))",
    )
    assert_equal(_count(by_sql^), 5)
    var files = "region=east/data_0.csv.gz\nregion=west/data_0.csv.gz\n"
    assert_equal(_files(d + "/by_plan"), files)
    assert_equal(_files(d + "/by_sql"), files)
    var regions: List[String] = [String("east"), String("west")]
    for i in range(len(regions)):
        var name = "/region=" + regions[i] + "/data_0.csv.gz"
        assert_true(
            _read(d + "/by_plan" + name) == _read(d + "/by_sql" + name),
            "the plan and SQL COPY wrote different bytes for " + name,
        )


def test_a_plan_writes_the_csv_dialect_copy_writes() raises:
    var ctx = SqlEngine(_options())
    var d = _sales_dir("dialect")
    var query = "SELECT id, region FROM " + _sales(d) + " ORDER BY id"
    var options = String("DELIMITER ';', QUOTE '''', NULL 'NA', HEADER false")
    var dialect = make_csv_write_dialect(
        Optional[String](";"), Optional[String]("'"), Optional[String](),
        Optional[String]("NA"), False, Optional[String](), Optional[String](),
    )
    var one = _envelope(
        ctx,
        query,
        WriteTarget(
            d + "/plan.csv", WFMT_CSV, WCOMP_UNCOMPRESSED, List[String](),
            dialect.copy(),
        ),
    )
    assert_equal(_count(_run(ctx.engine, one^)), 5)
    assert_equal(
        _count(run_sql(
            ctx, "COPY (" + query + ") TO '" + d + "/sql.csv' (" + options + ")"
        )),
        5,
    )
    assert_equal(
        String(unsafe_from_utf8=Span(_read(d + "/plan.csv"))),
        "1;east\n2;west\n3;east\n4;west\n5;east\n",
    )
    assert_true(
        _read(d + "/plan.csv") == _read(d + "/sql.csv"),
        "the plan and SQL COPY wrote different bytes for one CSV file",
    )
    var tree = _envelope(
        ctx,
        query,
        WriteTarget(
            d + "/plan_tree", WFMT_CSV, WCOMP_UNCOMPRESSED, [String("region")],
            dialect.copy(),
        ),
    )
    assert_equal(_count(_run(ctx.engine, tree^)), 5)
    assert_equal(
        _count(run_sql(
            ctx,
            "COPY (" + query + ") TO '" + d + "/sql_tree' (FORMAT csv, "
            + options + ", PARTITION_BY (region))",
        )),
        5,
    )
    assert_equal(
        String(unsafe_from_utf8=Span(_read(d + "/plan_tree/region=east/data_0.csv"))),
        "1\n3\n5\n",
    )
    var regions: List[String] = [String("east"), String("west")]
    for i in range(len(regions)):
        var name = "/region=" + regions[i] + "/data_0.csv"
        assert_true(
            _read(d + "/plan_tree" + name) == _read(d + "/sql_tree" + name),
            "the plan and SQL COPY wrote different bytes for " + name,
        )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
