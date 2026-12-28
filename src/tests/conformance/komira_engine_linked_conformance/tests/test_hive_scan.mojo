# =============================================================================
# A Hive tree registered by a glob and read by libkomira, against DuckDB
# =============================================================================
#
# The queries, files and answers are those of
# komira_multifile_scan_conformance's test_hive_scan, which runs them through
# `run_sql` in its own process. Here the SQL text is bound in this process and
# its plan bytes run through the published libkomira, loaded by file name; no
# engine code is imported.
#
# The tree is hive/yr=<int>/tag=<string>/dt=<date>/part-0.parquet: four leaf
# files, and the directory order (yr, tag, dt) is not the key order (dt, tag, yr).
# A row is its cells joined by '|' (a DATE as its days since 1970-01-01, a
# DECIMAL with its scale, a NULL as NULL), the form answers.sql writes. A query
# with ORDER BY is compared in order; any other as the sorted list of its rows.
#
# What each test proves:
#   * test_hive_queries_answer_duckdbs_rows: each h_* query of answers.tsv (a
#     filter on an integer, a string and a date partition column, which prunes
#     files; a filter on a data column; both; a partition column alone; GROUP BY
#     an integer and a string partition column; count(*); ORDER BY; a filter
#     that prunes every file) answers DuckDB's rows. SELECT * has DuckDB's
#     names, order and types: id, v, s, then dt, tag, yr (DATE, VARCHAR,
#     BIGINT), the partition columns after the data columns in key order.
#   * test_a_library_of_wrong_rows_fails_every_check: the same checks over
#     komira_so_door's wrong-row stand-in, whose every call succeeds, report
#     the names and types of SELECT *, the partition column types, and the
#     rows of every h_* query.
#   * test_one_changed_cell_is_reported: with one cell of one expected row
#     changed, that query alone is reported.
#   * test_a_refused_query_is_reported: text that does not bind is reported
#     with the binder's message, never taken for an answer.

from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import RecordBatch, Schema
from komira_so_door import SoDoor
from parquet_footers.parquet_footers import ParquetFooters, register_parquet_table
from plan_wire import plan_to_bytes
from runtime_paths import data_path
from scalar_arithmetic.decimal_cast import decimal_to_string
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import plan_from_sql

comptime WRONG_ROW_ABI = 1016
"""The ABI version the stand-in `wrong_row` reports."""
comptime WORKERS = 2


struct _Answers(Movable):
    """The rows of answers.tsv, in file order (by block, then position): the
    block each is in, the block's query text and the row."""

    var block: List[String]
    var query: List[String]
    var line: List[String]

    def __init__(out self):
        self.block = List[String]()
        self.query = List[String]()
        self.line = List[String]()

    def hive_blocks(self) -> List[Int]:
        """The first row of each h_* block, in file order."""
        var out = List[Int]()
        for i in range(len(self.block)):
            if not self.block[i].startswith("h_"):
                continue
            if i == 0 or self.block[i - 1] != self.block[i]:
                out.append(i)
        return out^

    def lines_of(self, name: String) -> List[String]:
        var out = List[String]()
        for i in range(len(self.block)):
            if self.block[i] == name:
                out.append(self.line[i])
        return out^


def _answers() raises -> _Answers:
    """The data rows of answers.tsv (the header dropped)."""
    var text = Path(data_path("answers.tsv")).read_text()
    var out = _Answers()
    var lines = text.split("\n")
    for i in range(1, len(lines)):
        var line = String(lines[i])
        if line.byte_length() == 0:
            continue
        var parts = line.split("\t")
        assert_equal(len(parts), 4, "answers.tsv, line " + String(i + 1))
        out.block.append(String(parts[0]))
        out.query.append(String(parts[1]))
        out.line.append(String(parts[3]))
    assert_true(len(out.hive_blocks()) >= 10, "too few Hive queries in answers.tsv")
    return out^


def _type_name(ref schema: Schema, col: Int) -> String:
    """The name DuckDB gives the type of column `col`."""
    var t = schema.field_arrow_type(col)
    if t == ArrowType.INT64:
        return "BIGINT"
    if t == ArrowType.STRING:
        return "VARCHAR"
    if t == ArrowType.DATE32:
        return "DATE"
    if t == ArrowType.DECIMAL128:
        return (
            "DECIMAL("
            + String(schema.field_decimal_precision(col))
            + ","
            + String(schema.field_decimal_scale(col))
            + ")"
        )
    return String(t)


def _cell(ref batch: RecordBatch, col: Int, row: Int) raises -> String:
    ref c = batch.column_at(col)
    if c.is_null_at(row):
        return "NULL"
    var t = batch.schema.field_arrow_type(col)
    if t == ArrowType.INT64:
        return String(c.as_primitive[DType.int64]().get(row))
    if t == ArrowType.DATE32:
        return String(c.as_primitive[DType.int32]().get(row))
    if t == ArrowType.STRING:
        return c.as_string().get(row)
    if t == ArrowType.FLOAT64:
        # No answer here has a DOUBLE; the stand-in's does.
        return String(c.as_primitive[DType.float64]().get(row))
    if t == ArrowType.DECIMAL128:
        return decimal_to_string(c.as_decimal128().get_i128(row), c.decimal_scale())
    raise Error("column " + String(col) + " is " + String(t) + ", not a type the checks print")


def _join(cells: List[String]) -> String:
    var out = String("")
    for i in range(len(cells)):
        if i > 0:
            out += "|"
        out += cells[i]
    return out^


def _sorted(var lines: List[String]) -> List[String]:
    for i in range(1, len(lines)):
        var j = i
        while j > 0 and lines[j - 1] > lines[j]:
            var t = String(lines[j - 1])
            lines[j - 1] = String(lines[j])
            lines[j] = t^
            j -= 1
    return lines^


struct _Result(Movable):
    """What the library answered: the rows as text and the schema as
    `<name>|<type>`, or why there is no answer."""

    var lines: List[String]
    var schema: List[String]
    var refusal: String

    def __init__(out self):
        self.lines = List[String]()
        self.schema = List[String]()
        self.refusal = String("")


struct _Session(Movable):
    """The Hive tree registered as `hv` in this process, and the library that
    runs the plans bound against it."""

    var door: SoDoor
    var catalog: SqlCatalog
    var footers: ParquetFooters

    def __init__(out self, var door: SoDoor) raises:
        self.door = door^
        self.catalog = SqlCatalog()
        self.footers = ParquetFooters()
        register_parquet_table(
            self.catalog, "hv", data_path("hive") + "/**/*.parquet", self.footers
        )

    def ask(mut self, text: String) -> _Result:
        var r = _Result()
        try:
            var plan = plan_to_bytes(plan_from_sql(text, self.catalog, self.footers))
            var table = self.door.run(plan)
            for c in range(table.num_columns()):
                r.schema.append(
                    table.schema().field_name(c) + "|" + _type_name(table.schema(), c)
                )
            for b in range(table.num_chunks()):
                ref batch = table.chunk(b)
                for row in range(batch.num_rows()):
                    var cells = List[String]()
                    for c in range(batch.num_columns()):
                        cells.append(_cell(batch, c, row))
                    r.lines.append(_join(cells))
        except e:
            r.refusal = String(e)
        return r^


def _libkomira() raises -> _Session:
    return _Session(SoDoor.open(workers=WORKERS))


def _compare(
    what: String,
    r: _Result,
    var got: List[String],
    var want: List[String],
    ordered: Bool,
    mut problems: List[String],
):
    """Appends a problem, `what` first, unless `got` is `want`."""
    if r.refusal.byte_length() > 0:
        problems.append(what + " -- " + r.refusal)
        return
    if not ordered:
        got = _sorted(got^)
        want = _sorted(want^)
    if got == want:
        return
    var msg = what + "\n    DuckDB: " + String(len(want)) + " rows"
    for i in range(min(len(want), 6)):
        msg += "\n      " + want[i]
    msg += "\n    komira: " + String(len(got)) + " rows"
    for i in range(min(len(got), 6)):
        msg += "\n      " + got[i]
    problems.append(msg)


def _hive_problems(mut s: _Session, ref answers: _Answers) raises -> List[String]:
    """Every check of the Hive tree, each that fails as one problem: `schema_hv`
    (the names, order and types of SELECT *), `types_hv` (the types of its last
    three columns, the partition columns), then the rows of each h_* query."""
    var problems = List[String]()
    var star = s.ask("select * from hv limit 1")
    var schema = answers.lines_of("schema_hv")
    assert_true(len(schema) > 0, "schema_hv is not in answers.tsv")
    _compare("schema_hv", star, star.schema.copy(), schema^, True, problems)
    var types = List[String]()
    for i in range(max(len(star.schema) - 3, 0), len(star.schema)):
        types.append(String(star.schema[i].split("|")[1]))
    var typed: List[String] = [_join(types)]
    var type_answer = answers.lines_of("types_hv")
    assert_equal(len(type_answer), 1, "types_hv of answers.tsv")
    _compare("types_hv", star, typed^, type_answer^, True, problems)
    for at in answers.hive_blocks():
        ref name = answers.block[at]
        ref text = answers.query[at]
        var r = s.ask(text)
        _compare(
            name + ": " + text,
            r,
            r.lines.copy(),
            answers.lines_of(name),
            " order by " in text.lower(),
            problems,
        )
    return problems^


def _text(problems: List[String]) -> String:
    var out = String(len(problems)) + " checks differ from DuckDB:"
    for i in range(len(problems)):
        out += "\n  " + problems[i]
    return out^


def test_hive_queries_answer_duckdbs_rows() raises:
    var s = _libkomira()
    var problems = _hive_problems(s, _answers())
    assert_equal(len(problems), 0, _text(problems))


def test_a_library_of_wrong_rows_fails_every_check() raises:
    var answers = _answers()
    var s = _Session(
        SoDoor.open_at(
            data_path("standin/wrong_row.lib"), expected_abi=WRONG_ROW_ABI
        )
    )
    var problems = _hive_problems(s, answers)
    var blocks = answers.hive_blocks()
    assert_equal(len(problems), len(blocks) + 2, _text(problems))
    assert_true(problems[0].startswith("schema_hv\n"), problems[0])
    assert_true("\n      city|VARCHAR" in problems[0], problems[0])
    assert_true(problems[1].startswith("types_hv\n"), problems[1])
    assert_true(problems[1].endswith("\n      BIGINT|VARCHAR|float64"), problems[1])
    for i in range(len(blocks)):
        # Each is a difference of rows, the stand-in's four against DuckDB's.
        ref problem = problems[i + 2]
        assert_true(problem.startswith(answers.block[blocks[i]] + ": "), problem)
        assert_true("\n    komira: 4 rows\n" in problem, problem)
        assert_true("|Bergen|7.5" in problem, problem)


def test_one_changed_cell_is_reported() raises:
    var answers = _answers()
    var changed = -1
    for i in range(len(answers.block)):
        if answers.block[i] == "h_group_int":
            changed = i
    assert_true(changed >= 0, "h_group_int is not in answers.tsv")
    answers.line[changed] = answers.line[changed] + "0"
    var s = _libkomira()
    var problems = _hive_problems(s, answers)
    assert_equal(len(problems), 1, _text(problems))
    assert_true(problems[0].startswith("h_group_int: "), problems[0])
    assert_true(answers.line[changed] in problems[0], problems[0])


def test_a_refused_query_is_reported() raises:
    var answers = _answers()
    var at = answers.hive_blocks()[0]
    answers.query[at] = "select nosuch from hv"
    var s = _libkomira()
    var problems = _hive_problems(s, answers)
    assert_equal(len(problems), 1, _text(problems))
    assert_true(
        problems[0].startswith(answers.block[at] + ": select nosuch from hv -- "), problems[0]
    )
    assert_true("nosuch" in s.ask("select nosuch from hv").refusal)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
