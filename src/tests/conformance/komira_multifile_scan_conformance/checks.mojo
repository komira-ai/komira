"""The checks of the multi-file scan tests: each is a SQL text and DuckDB's
answer to it, read from answers.tsv, which the test declares. The test runs the
text over the staged files through the library it opened (libkomira, or a
stand-in the checks must fail) and gives the check the table; the check returns
its problem, or "" for DuckDB's rows. A row is its
cells joined by '|' (a DATE as its days since 1970-01-01, a DECIMAL with its
scale, a NULL as NULL), the form answers.sql writes. A query with ORDER BY is
compared in order; any other query as the sorted list of its rows."""

from std.pathlib import Path
from std.testing import assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import RecordBatch, Schema
from arrow.table import Table
from runtime_paths import data_path
from scalar_arithmetic.decimal_cast import decimal_to_string


struct _Answers(Movable):
    """The rows of answers.tsv: (block, query, position, row), in file order
    (by block, then position)."""

    var block: List[String]
    var query: List[String]
    var line: List[String]

    def __init__(out self):
        self.block = List[String]()
        self.query = List[String]()
        self.line = List[String]()

    def names(self) -> List[String]:
        """Each block name once, in file order."""
        var out = List[String]()
        for i in range(len(self.block)):
            if len(out) == 0 or out[len(out) - 1] != self.block[i]:
                out.append(self.block[i])
        return out^

    def lines_of(self, name: String) -> List[String]:
        var out = List[String]()
        for i in range(len(self.block)):
            if self.block[i] == name:
                out.append(self.line[i])
        return out^

    def query_of(self, name: String) -> String:
        for i in range(len(self.block)):
            if self.block[i] == name:
                return self.query[i]
        return String("")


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
        # `parts` borrows `line`: the message takes a copy, so `line` stays
        # whole for the reads below.
        assert_equal(len(parts), 4, "answers.tsv row: " + line.copy())
        out.block.append(String(parts[0]))
        out.query.append(String(parts[1]))
        out.line.append(String(parts[3]))
    assert_true(len(out.block) > 0, "answers.tsv holds no row")
    return out^


def _type_name(ref schema: Schema, col: Int) -> String:
    """The name DuckDB gives the type of column `col`."""
    var t = schema.field_arrow_type(col)
    if t == ArrowType.INT64:
        return "BIGINT"
    if t == ArrowType.INT32:
        return "INTEGER"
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
    if t == ArrowType.INT32 or t == ArrowType.DATE32:
        return String(c.as_primitive[DType.int32]().get(row))
    if t == ArrowType.STRING:
        return c.as_string().get(row)
    if t == ArrowType.FLOAT64:
        # No answer here has a DOUBLE; the stand-in's does.
        return String(c.as_primitive[DType.float64]().get(row))
    if t == ArrowType.DECIMAL128:
        return decimal_to_string(
            c.as_decimal128().get_i128(row), c.decimal_scale()
        )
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


def _is_ordered(text: String) -> Bool:
    return text.lower().find(" order by ").or_else(-1) >= 0


def _difference(
    name: String, text: String, var got: List[String], var want: List[String], ordered: Bool
) -> String:
    """What differs between the lines `got` and `want`, or "" when none does."""
    if not ordered:
        got = _sorted(got^)
        want = _sorted(want^)
    var same = len(got) == len(want)
    if same:
        for i in range(len(got)):
            if got[i] != want[i]:
                same = False
                break
    if same:
        return String("")
    var msg = name + ": " + text + "\n    DuckDB: " + String(len(want)) + " rows"
    for i in range(min(len(want), 6)):
        msg += "\n      " + want[i]
    msg += "\n    komira: " + String(len(got)) + " rows"
    for i in range(min(len(got), 6)):
        msg += "\n      " + got[i]
    return msg^


struct Check(Copyable):
    """One SQL text and the lines DuckDB answers it with."""

    var name: String
    """The block of answers.tsv it is held to."""
    var text: String
    var want: List[String]
    var of_schema: Bool
    """Whether `want` is `<name>|<type>` of each column, in order, and not the
    rows."""

    def __init__(out self, name: String, text: String, answers: _Answers, of_schema: Bool = False) raises:
        self.name = name.copy()
        self.text = text.copy()
        self.want = answers.lines_of(name)
        self.of_schema = of_schema
        assert_true(len(self.want) > 0, name + " is not in answers.tsv")

    def problem(self, table: Table) raises -> String:
        """What differs between `table` and DuckDB's answer, or ""."""
        var got = List[String]()
        if self.of_schema:
            for c in range(table.num_columns()):
                got.append(table.schema().field_name(c) + "|" + _type_name(table.schema(), c))
            return _difference(self.name, self.text, got^, self.want.copy(), True)
        for b in range(table.num_chunks()):
            ref batch = table.chunk(b)
            for row in range(batch.num_rows()):
                var cells = List[String]()
                for c in range(batch.num_columns()):
                    cells.append(_cell(batch, c, row))
                got.append(_join(cells))
        return _difference(self.name, self.text, got^, self.want.copy(), _is_ordered(self.text))

    def refused(self, step: String, reason: String) -> String:
        """The problem of a query that was refused: every check wants rows."""
        return self.name + ": " + self.text + " -- refused at " + step + ": " + reason


def directory_checks() raises -> List[Check]:
    """The three files of dir3/ registered as the table `dir3` by their
    directory: SELECT * names, order and types, and every d_* query of
    answers.tsv (the query text is answers.tsv's own)."""
    var answers = _answers()
    var out = List[Check]()
    out.append(Check("schema_dir3", "select * from dir3 limit 1", answers, of_schema=True))
    var names = answers.names()
    for i in range(len(names)):
        if names[i].startswith("d_"):
            out.append(Check(names[i], answers.query_of(names[i]), answers))
    assert_true(len(out) >= 7, "too few directory queries in answers.tsv")
    return out^


def glob_checks() raises -> List[Check]:
    """Globs and the Hive option in SQL text, with no table registered: each
    answers the rows of the matching block of answers.tsv."""
    var answers = _answers()
    var dir3 = data_path("dir3")
    var hive = data_path("hive")
    var out = List[Check]()
    out.append(Check("g_all", "select id, g from read_parquet('" + dir3 + "/*.parquet') order by id", answers))
    out.append(Check("g_from", "select count(*) as n from '" + dir3 + "/*.parquet'", answers))
    out.append(Check("g_brace", "select id, s from read_parquet('" + dir3 + "/part-{0,2}.parquet') order by id", answers))
    out.append(Check("g_hive", "select id, dt, tag, yr from read_parquet('" + hive + "/**/*.parquet') order by id", answers))
    out.append(
        Check(
            "g_hive",
            "select id, dt, tag, yr from read_parquet('" + hive
            + "/**/*.parquet', hive_partitioning = true) order by id",
            answers,
        )
    )
    out.append(
        Check(
            "g_hive_off",
            "select * from read_parquet('" + hive + "/**/*.parquet', hive_partitioning = false) order by id",
            answers,
        )
    )
    return out^


def assert_no_problems(problems: List[String]) raises:
    if len(problems) == 0:
        return
    var text = String(len(problems)) + " answers differ from DuckDB:\n"
    for i in range(min(len(problems), 20)):
        text += "  " + problems[i] + "\n"
    assert_true(False, text)


def assert_every_check_differs(problems: List[String], checks: List[Check]) raises:
    """`problems` holds one problem for each check of `checks`, in order, and
    each is the four rows (or three columns) of the wrong-row stand-in against
    DuckDB's, not a refusal."""
    assert_equal(len(problems), len(checks))
    for i in range(len(checks)):
        assert_true(problems[i].startswith(checks[i].name + ": "), problems[i])
        var got = "\n    komira: 3 rows\n" if checks[i].of_schema else "\n    komira: 4 rows\n"
        assert_true(got in problems[i], problems[i])
