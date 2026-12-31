"""What the decimal compare tests share, whichever way they reach the engine:
the rows of DuckDB's .tsv answers, the comparison operators, the query a WHERE
text is asked with, the reading of its answer, and the verdict against DuckDB's.
Nothing here runs a query."""

from std.pathlib import Path
from std.testing import assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import RecordBatch
from runtime_paths import data_path


# The comparison operators, in the order compare_<col>.tsv lists them, with
# the operator that reads the same comparison with its operands swapped.
comptime OPS = 6


def op_text(i: Int) -> String:
    if i == 0:
        return "<"
    if i == 1:
        return "<="
    if i == 2:
        return ">"
    if i == 3:
        return ">="
    if i == 4:
        return "="
    return "<>"


def flipped_op(i: Int) -> String:
    if i == 0:
        return ">"
    if i == 1:
        return ">="
    if i == 2:
        return "<"
    if i == 3:
        return "<="
    if i == 4:
        return "="
    return "<>"


def rows_of(rel: String) raises -> List[List[String]]:
    """The data rows of a DuckDB TSV (the header dropped), cell by cell."""
    var text = Path(data_path(rel)).read_text()
    var out = List[List[String]]()
    var lines = text.split("\n")
    for i in range(1, len(lines)):
        var line = String(lines[i])
        if line.byte_length() == 0:
            continue
        var cells = List[String]()
        var parts = line.split("\t")
        for j in range(len(parts)):
            cells.append(String(parts[j]))
        out.append(cells^)
    return out^


struct Answer(Movable):
    """What the engine made of a WHERE text: the rows it keeps and the sum of
    their id, or the reason it refused the query (`refusal`), or what kept the
    test from an answer (`failure`), which DuckDB's never matches."""

    var rows: Int
    var id_sum: Int
    var refusal: String
    var failure: String

    def __init__(out self, rows: Int = 0, id_sum: Int = 0):
        self.rows = rows
        self.id_sum = id_sum
        self.refusal = String("")
        self.failure = String("")

    @staticmethod
    def refused(var reason: String) -> Answer:
        var a = Answer()
        a.refusal = "refused at " + reason
        return a^

    @staticmethod
    def failed(var why: String) -> Answer:
        var a = Answer()
        a.failure = why^
        return a^


def where_query(table: String, where_text: String) -> String:
    """The query whose one row `read_answer` reads."""
    return "select count(*), sum(id) from " + table + " where " + where_text


def _read_sum(ref batch: RecordBatch) raises -> Int:
    ref col = batch.column_at(1)
    if col.is_null_at(0):
        return 0
    if col.arrow_type == ArrowType.INT64:
        return Int(col.as_primitive[DType.int64]().get(0))
    if col.arrow_type == ArrowType.DECIMAL128:
        return Int(col.as_decimal128().get_i128(0).cast[DType.int64]())
    raise Error("sum(id) came back as " + String(col.arrow_type))


def read_answer(ref batch: RecordBatch) raises -> Answer:
    """The one row of `where_query`'s answer."""
    if batch.num_rows() != 1:
        raise Error("the answer has " + String(batch.num_rows()) + " rows, not 1")
    return Answer(
        Int(batch.column_at(0).as_primitive[DType.int64]().get(0)),
        _read_sum(batch),
    )


def judge(
    where_text: String,
    got: Answer,
    want_rows: Int,
    want_sum: Int,
    want_errors: Int,
    mut problems: List[String],
):
    """DuckDB keeps `want_rows` rows (id sum `want_sum`) for `where_text`, or,
    when `want_errors` is above 0, raises a conversion error for that many
    rows: then the query must be refused, with a reason that names the
    type DuckDB's message names too (DECIMAL(38, s), or INT32 for an integer
    overflow). Appends a problem unless `got` is that."""
    if got.failure.byte_length() > 0:
        problems.append(where_text + ": no answer: " + got.failure)
        return
    if want_errors > 0:
        if got.refusal.byte_length() == 0:
            problems.append(
                where_text
                + ": DuckDB raises a conversion error ("
                + String(want_errors)
                + " rows), komira answers "
                + String(got.rows)
                + " rows (id sum "
                + String(got.id_sum)
                + ")"
            )
        elif (
            got.refusal.find("DECIMAL(").or_else(-1) < 0
            and got.refusal.find("INT").or_else(-1) < 0
            and got.refusal.find("Overflow").or_else(-1) < 0
        ):
            problems.append(
                where_text
                + ": DuckDB raises an error, komira refuses with a reason that"
                " names no DECIMAL or INT type: "
                + got.refusal
            )
        return
    if got.refusal.byte_length() > 0:
        problems.append(where_text + ": " + got.refusal)
    elif got.rows != want_rows or got.id_sum != want_sum:
        problems.append(
            where_text
            + ": DuckDB keeps "
            + String(want_rows)
            + " rows (id sum "
            + String(want_sum)
            + "), komira keeps "
            + String(got.rows)
            + " (id sum "
            + String(got.id_sum)
            + ")"
        )


def assert_no_problems(problems: List[String]) raises:
    if len(problems) == 0:
        return
    var text = String(len(problems)) + " answers differ from DuckDB:\n"
    for i in range(min(len(problems), 40)):
        text += "  " + problems[i] + "\n"
    assert_true(False, text)
