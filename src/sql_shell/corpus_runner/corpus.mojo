# =============================================================================
# corpus_runner/corpus.mojo -- a corpus, its cases and the lists, as read
# =============================================================================
#
# A corpus of src/tests/conformance/komira_sql_conformance is a directory of
# cases/<corpus>/: each case's <case>.sql (its row order line, comment lines,
# one SELECT) beside DuckDB's committed answer <case>.tsv, and tables.sql,
# which no runner reads. Its tables are the Parquet files the pinned DuckDB
# wrote from that tables.sql, one <table>.parquet each, registered under
# <table>: nothing here runs CREATE TABLE.
#
# A list (the corpus's refusals.tsv and differences.tsv, the shell's
# corpus_gaps.tsv) is `#` comment lines and one line per case,
# `<corpus>/<case>` TAB the text it holds, each line ending in LF.
#
# Everything is read strictly: a case with no answer, an answer with no case,
# any other file, a corpus with no case or no table, and a malformed list
# line are refused, every problem of one directory or list in one error.
# =============================================================================

from std.collections import Dict
from std.os import listdir

comptime _ORDER_QUERY = "-- order: query"
comptime _ORDER_ROWS = "-- order: rows"


struct SqlCase(Copyable, Movable):
    """One case: its name within its corpus, its row order, the query the
    shell runs, and DuckDB's committed answer."""

    var name: String
    var rows_order: Bool
    """True for `-- order: rows` (the answer is compared with its rows sorted
    as the corpus sorts them), False for `-- order: query`."""
    var query: String
    var answer: String

    def __init__(out self, var name: String, rows_order: Bool, var query: String, var answer: String):
        self.name = name^
        self.rows_order = rows_order
        self.query = query^
        self.answer = answer^


struct CaseText(Copyable, Movable):
    """A case's text as a runner reads it: its row order and its query."""

    var rows_order: Bool
    var query: String

    def __init__(out self, rows_order: Bool, var query: String):
        self.rows_order = rows_order
        self.query = query^


struct CorpusTable(Copyable, Movable):
    """A table of a corpus: the name a case reads it by, and its Parquet
    file."""

    var name: String
    var file: String

    def __init__(out self, var name: String, var file: String):
        self.name = name^
        self.file = file^


struct Corpus(Copyable, Movable):
    """A corpus: its name, its cases in byte order of their names, and its
    tables in byte order of theirs."""

    var name: String
    var cases: List[SqlCase]
    var tables: List[CorpusTable]

    def __init__(out self, var name: String, var cases: List[SqlCase], var tables: List[CorpusTable]):
        self.name = name^
        self.cases = cases^
        self.tables = tables^


def parse_case(name: String, text: String) raises -> CaseText:
    """The row order and query of the case `name` from its file's `text`:
    the first line names the order; every comment line and blank line is
    dropped and the others are trimmed and joined with one space, so the
    query is one line and a parse refusal's position reads `line 1`.

    Raises:
        Error naming the case when its first line is not exactly
        `-- order: query` or `-- order: rows`, or when no line is left after
        the comment lines.
    """
    var lines = text.split("\n")
    var first = String(lines[0])
    if first != _ORDER_QUERY and first != _ORDER_ROWS:
        raise Error(name + ': the first line must be "' + _ORDER_QUERY + '" or "' + _ORDER_ROWS + '"')
    var query = String("")
    for line in lines:
        var l = String(String(line).strip())
        if l == "" or l.startswith("--"):
            continue
        if query != "":
            query += " "
        query += l
    if query == "":
        raise Error(name + ": no query after the comment lines")
    return CaseText(first == _ORDER_ROWS, query^)


def _stems(files: List[String], suffix: String) -> List[String]:
    """The names in `files` ending in `suffix`, without it, in order."""
    var out = List[String]()
    for f in files:
        if f.endswith(suffix):
            out.append(String(f[byte = 0 : f.byte_length() - suffix.byte_length()]))
    return out^


def _has(names: List[String], name: String) -> Bool:
    for n in names:
        if n == name:
            return True
    return False


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _sorted_entries(dir: String) raises -> List[String]:
    var out = List[String]()
    for entry in listdir(dir):
        out.append(String(entry))
    sort(out)
    return out^


def read_corpus(name: String, cases_dir: String, tables_dir: String) raises -> Corpus:
    """The corpus `name`: its cases from `cases_dir` (`<case>.sql` with
    `<case>.tsv`, and tables.sql) and its tables from `tables_dir`
    (`<table>.parquet`).

    Raises:
        Error holding every problem, one line each: a file that is no case,
        answer or tables.sql; a case with no answer; an answer with no case;
        a corpus with no case; a tables directory with no Parquet file. Then
        the error of the first case whose text `parse_case` refuses.
    """
    var files = _sorted_entries(cases_dir)
    var sqls = List[String]()
    var sql_stems = _stems(files, ".sql")
    for s in sql_stems:
        if s != "tables":
            sqls.append(s)
    var tsvs = _stems(files, ".tsv")
    var problems = List[String]()
    for f in files:
        if not f.endswith(".sql") and not f.endswith(".tsv"):
            problems.append(name + "/" + f + ": not a case (<case>.sql), an answer (<case>.tsv) or tables.sql")
    for s in sqls:
        if not _has(tsvs, s):
            problems.append(name + "/" + s + ": a case with no answer (" + s + ".tsv)")
    for t in tsvs:
        if not _has(sqls, t):
            problems.append(name + "/" + t + ": an answer with no case (" + t + ".sql)")
    if len(sqls) == 0:
        problems.append(name + ": no case in " + cases_dir)
    var tables = List[CorpusTable]()
    var parquet_stems = _stems(_sorted_entries(tables_dir), ".parquet")
    for t in parquet_stems:
        tables.append(CorpusTable(t, tables_dir + "/" + t + ".parquet"))
    if len(tables) == 0:
        problems.append(name + ": no <table>.parquet in " + tables_dir)
    if len(problems) > 0:
        var message = problems[0]
        for i in range(1, len(problems)):
            message += "\n" + problems[i]
        raise Error(message)
    var cases = List[SqlCase]()
    for s in sqls:
        var text = parse_case(name + "/" + s, _read(cases_dir + "/" + s + ".sql"))
        cases.append(SqlCase(s, text.rows_order, text.query, _read(cases_dir + "/" + s + ".tsv")))
    return Corpus(name, cases^, tables^)


def _is_word(text: String) -> Bool:
    """Whether `text` is one or more of `[A-Za-z0-9_]`."""
    if text.byte_length() == 0:
        return False
    for b in text.as_bytes():
        var letter = (b | 32) >= 97 and (b | 32) <= 122
        var digit = b >= 48 and b <= 57
        if not letter and not digit and b != 95:
            return False
    return True


def _is_case_key(key: String) -> Bool:
    """Whether `key` is `<corpus>/<case>`, each a word."""
    var slash = key.find("/").or_else(-1)
    if slash < 0:
        return False
    return _is_word(String(key[byte = 0 : slash])) and _is_word(
        String(key[byte = slash + 1 : key.byte_length()])
    )


def parse_list(file: String, text: String) raises -> Dict[String, String]:
    """The lines of the list `text` (`file` names it in an error): case to
    text, in the list's order. `#` lines are comments.

    Raises:
        Error holding every problem, one line each: a last line with no LF;
        a line that is not `<corpus>/<case>` TAB a non-empty text (an empty
        line included), by its number; a case listed twice, by the second
        line's number.
    """
    var out = Dict[String, String]()
    var problems = List[String]()
    if text != "" and not text.endswith("\n"):
        problems.append(file + ": the last line does not end in LF")
    var lines = text.split("\n")
    # The text after the last LF is no line.
    for i in range(len(lines) - 1):
        var line = String(lines[i])
        if line.startswith("#"):
            continue
        var tab = line.find("\t").or_else(-1)
        var key = line
        var value = String("")
        if tab >= 0:
            key = String(line[byte = 0 : tab])
            value = String(line[byte = tab + 1 : line.byte_length()])
        var at = file + " line " + String(i + 1)
        if not _is_case_key(key) or value == "":
            problems.append(at + ': not "<corpus>/<case>" TAB a non-empty text')
        elif key in out:
            problems.append(at + ": " + key + " is listed twice")
        else:
            out[key] = value
    if len(problems) > 0:
        var message = problems[0]
        for i in range(1, len(problems)):
            message += "\n" + problems[i]
        raise Error(message)
    return out^
