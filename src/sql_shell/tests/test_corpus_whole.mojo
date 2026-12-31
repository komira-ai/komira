# =============================================================================
# The whole SQL conformance corpus: run_sql and the shell answer alike
# =============================================================================
#
# The differential test of the SQL split over every case of the conformance
# corpus (src/tests/conformance/komira_sql_conformance), with both of its
# lists. Every case runs twice over its corpus's tables as Parquet:
#
# - the old path: sql_run's `run_sql` in this process: the case is bound here
#   against sql_run's own catalog, with the tables registered, and the plan
#   runs with sdk_exec's run_plan_with;
# - the new path: a `SqlShell` with the same tables, which binds and encodes
#   the case here and runs the plan bytes through libkomira's plan door.
#
# The cases are every `cases/<corpus>/<case>.sql` but `tables.sql`, read from
# the staged directory (none is named in this file), in byte order of
# `<corpus>/<case>`, the order the corpus's runners read them in. A case's
# query is its lines but the comment lines, each trimmed, joined with a space
# (the runners' rule, so a parse refusal's place reads line 1). Both paths run
# with the same worker count, each corpus on a fresh context and a fresh shell.
#
# What each case is held to:
#
# - equal bytes: the canonical text of each path's result (komira_plan_harness:
#   the schema line, then one line per row, so the column types are compared
#   too), its row lines sorted when the case's first line is `-- order: rows`;
#   or, for a refusal, the same text, `<step>: <reason>`, built from run_sql's
#   refusal as libkomira's SQL call builds it;
# - equal list lines: each path's answer is written as the corpus writes
#   DuckDB's (komira_corpus_answer.answer_text, the corpus's answer
#   spelling) and compared with the committed `<case>.tsv`
#   (answer_difference). That gives the path's line of the corpus's two lists
#   (README.md, "Runners"): a refusal is the line `refusals.tsv` holds, an
#   answer that differs from DuckDB's is the line `differences.tsv` holds, and
#   an answer equal to DuckDB's is a line of neither. Each path's line must be
#   exactly the line the lists hold for the case, and nothing else may list it.
#
# What a cell of the list lines is held to depends on the host
# (komira_corpus_answer's difference.mojo). On linux-x86_64, the host the
# corpus's answers were written on, every cell is held byte for byte, a NaN's
# sign included. On any other host a NaN cell is alike a NaN cell whatever its
# sign (IEEE 754 leaves the sign of the NaN an invalid operation makes to the
# CPU, and ARM clears the bit x86 sets), and in a case that calls a
# transcendental function a DOUBLE cell is alike within 4 ulp
# (komira_plan_harness's libm_rule: that host's libm is not glibc). Nothing
# else is alike: -0.0 and 0.0, inf and -inf, digits further apart and the sign
# of anything but a NaN all still differ. There, a case differences.tsv lists
# whose answer is alike DuckDB's only under that rule holds too, and so does
# one whose listed row line is alike under that rule when the path's line is
# the listed line without that row part (komira_corpus_answer's
# listed_difference_holds): the listed line is the reference host's, which
# that host still holds exactly.
#
# The known gaps (`corpus_gaps.tsv`, beside this file) are the cases the shell
# does not yet answer as run_sql does, each with the shell's refusal word for
# word. A gap case still runs through both paths: run_sql is held to the
# corpus's lists as every other case is, and the shell's refusal to the gap's
# line. A gap case the two paths answer alike, a shell refusal other than the
# line, and a gap line naming no case each fail the run, so closing a gap
# shows as a line to remove.
#
# A list line naming no case of the corpus, a case both corpus lists name, and
# an answer the corpus spelling cannot write fail the run too. Every case runs
# and every problem is reported (one short line each at the end), so one
# changed case is one line of the failure.
#
# What the test proves:
#   * test_the_corpus_answers_alike: every case of the corpus, but the known
#     gaps, is answered with the same canonical text, or refused with the same
#     text, by run_sql and by the shell; each path's line of refusals.tsv and
#     differences.tsv is the line the lists hold; each known gap is refused by
#     the shell with its line and answered otherwise by run_sql; every line of
#     the three lists names a case; and the run holds cases answered as
#     DuckDB, refused and differing. Catches a binder, encoder, optimizer or
#     plan door change that alters any case's answer, the type of a column of
#     it, or its refusal (on one path or on both), a refusal whose text
#     drifts, a closed gap left listed, and a list line left behind.
from std.collections import Dict
from std.os import listdir
from std.testing import TestSuite, assert_equal, assert_true

from arrow.table import Table
from komira_corpus_answer import (
    AnswerRule,
    answer_difference,
    answer_text,
    answer_text_of_batches,
    is_reference_host,
    listed_difference_holds,
)
from komira_plan_harness import CanonPolicy, render_batch, render_table
from runtime_paths import data_path, read_data
from sdk_exec.engine_options import EngineOptions
from sql_run.sql_run import SqlEngine, register_parquet, run_sql
from sql_shell import SqlShell

comptime _WORKERS = 2
comptime _REFUSALS = "refusals.tsv"
comptime _DIFFERENCES = "differences.tsv"
comptime _GAPS = "corpus_gaps.tsv"


def _names(dir: String, suffix: String) raises -> List[String]:
    """The entries of the staged directory `dir` ending in `suffix`, without
    it, in byte order; `tables.sql` is not a case."""
    var out = List[String]()
    for entry in listdir(data_path(dir)):
        var f = String(entry)
        if f.endswith(suffix) and f != "tables.sql":
            out.append(String(f[byte = 0 : f.byte_length() - suffix.byte_length()]))
    sort(out)
    return out^


def _cases() raises -> List[String]:
    """Every case of the corpus, `<corpus>/<case>`, in byte order."""
    var out = List[String]()
    for corpus in _names("cases", ""):
        for stem in _names("cases/" + corpus, ".sql"):
            out.append(corpus + "/" + stem)
    return out^


def _list(file: String) raises -> Dict[String, String]:
    """A list (`<case>` TAB its text, `#` comment lines): case to text. A line
    with no TAB, an empty text and a case listed twice are refused."""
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
    a space."""
    var out = String("")
    for line in text.split("\n"):
        var l = String(String(line).strip())
        if l == "" or l.startswith("--"):
            continue
        if out != "":
            out += " "
        out += l
    return out^


def _canonical(var text: String, ordered: Bool) -> String:
    """`text` (a canonical result) with its row lines sorted unless
    `ordered`: the comment lines and the schema line first, as written."""
    if ordered:
        return text^
    var head = String("")
    var rows = List[String]()
    var schema_seen = False
    for line in text.split("\n"):
        var l = String(line)
        if l.startswith("#") or not schema_seen:
            head += l + "\n"
            if not l.startswith("#"):
                schema_seen = True
        else:
            rows.append(l^)
    sort(rows)
    for i in range(len(rows)):
        head += rows[i] + "\n"
    return head^


struct _Outcome(Movable):
    """What one path did with a case: its canonical answer or its refusal
    text (`<step>: <reason>`), and its line of the corpus's lists: the file
    (empty for an answer alike DuckDB's under the host's rule) and the text.
    `folded` is an answer alike DuckDB's under the host's rule that is not
    equal to it byte for byte (never on the reference host)."""

    var text: String
    var refused: Bool
    var file: String
    var line: String
    var folded: Bool

    def __init__(
        out self, var text: String, refused: Bool, var file: String, var line: String, folded: Bool = False
    ):
        self.text = text^
        self.refused = refused
        self.file = file^
        self.line = line^
        self.folded = folded

    @staticmethod
    def refusal(text: String) -> _Outcome:
        return _Outcome(text, True, String(_REFUSALS), text)

    @staticmethod
    def answer(var canonical: String, corpus_text: String, want: String, rule: AnswerRule) -> _Outcome:
        """An answer, its line from its corpus spelling `corpus_text` against
        DuckDB's `want` under the host's `rule`."""
        var d = answer_difference(corpus_text, want, rule)
        if d:
            return _Outcome(canonical^, False, String(_DIFFERENCES), d.value())
        var folded = Bool(answer_difference(corpus_text, want))
        return _Outcome(canonical^, False, String(""), String(""), folded)

    def says(self) -> String:
        """What the path did, in a few words, for a problem line."""
        if self.refused:
            return "refuses it: " + self.text
        if self.file == "":
            return "answers it as DuckDB"
        return "answers it, differing: " + self.line


struct _Tally(Movable):
    var cases: Int
    var as_duckdb: Int
    var refused: Int
    var differing: Int
    var gaps: Int
    var problems: List[String]

    def __init__(out self):
        self.cases = 0
        self.as_duckdb = 0
        self.refused = 0
        self.differing = 0
        self.gaps = 0
        self.problems = List[String]()


def _old(mut ctx: SqlEngine, query: String, ordered: Bool, want: String, rule: AnswerRule) raises -> _Outcome:
    """The case through `run_sql` in process."""
    var old = run_sql(ctx, query)
    if old.refusal:
        ref r = old.refusal.value()
        var reason = r.reason
        if ctx.parse_position:
            reason += " at " + String(ctx.parse_position.value())
        return _Outcome.refusal(r.step + ": " + reason)
    try:
        var canonical = String("")
        for k in range(len(old.batches)):
            canonical += render_batch(old.batches[k], CanonPolicy.total()).to_text()
        return _Outcome.answer(
            _canonical(canonical^, ordered), answer_text_of_batches(old.batches, not ordered), want, rule
        )
    except e:
        return _Outcome("unwritable answer: " + String(e), False, String("unwritable"), String(e))


def _new(mut shell: SqlShell, query: String, ordered: Bool, want: String, rule: AnswerRule) -> _Outcome:
    """The case through the shell and libkomira's plan door."""
    var table: Table
    try:
        table = shell.run(query)
    except e:
        return _Outcome.refusal(e.message)
    try:
        return _Outcome.answer(
            _canonical(render_table(table, CanonPolicy.total()).to_text(), ordered),
            answer_text(table, not ordered),
            want,
            rule,
        )
    except e:
        return _Outcome("unwritable answer: " + String(e), False, String("unwritable"), String(e))


def _hold_lists(
    name: String,
    path: String,
    outcome: _Outcome,
    refusals: Dict[String, String],
    differences: Dict[String, String],
    rule: AnswerRule,
    mut tally: _Tally,
) raises:
    """`outcome`'s line against the lines the corpus's lists hold for `name`:
    exactly its line, in its file, and no other, under the host's `rule`."""
    var listed = List[String]()
    var held = False
    var r = refusals.get(name)
    if r:
        listed.append(String(_REFUSALS) + " lists " + r.value())
        held = outcome.file == _REFUSALS and outcome.line == r.value()
    var d = differences.get(name)
    if d:
        listed.append(String(_DIFFERENCES) + " lists " + d.value())
        # Off the reference host a listed case whose answer is alike DuckDB's
        # only under the host's rule holds, and so does one whose listed row
        # line the rule makes alike: the listed line is the reference host's.
        held = outcome.folded or (
            (outcome.file == _DIFFERENCES or outcome.file == "")
            and listed_difference_holds(outcome.line, d.value(), rule)
        )
    if len(listed) > 1:
        held = False
    elif len(listed) == 0:
        held = outcome.file == ""
    if held:
        return
    var holds = String("no list holds it")
    if len(listed) > 0:
        holds = listed[0]
        for i in range(1, len(listed)):
            holds += "; " + listed[i]
    var change = String("")
    if outcome.file == _REFUSALS or outcome.file == _DIFFERENCES:
        change = " (" + outcome.file + ": + " + name + "\t" + outcome.line + ")"
    tally.problems.append(name + ": " + path + " " + outcome.says() + "; " + holds + change)


def _run_corpus(
    corpus: String,
    cases: List[String],
    refusals: Dict[String, String],
    differences: Dict[String, String],
    gaps: Dict[String, String],
    mut tally: _Tally,
) raises:
    """Run `cases` of `corpus` through both paths, each on a fresh context
    and shell with the corpus's tables."""
    var ctx = SqlEngine(EngineOptions(worker_count=_WORKERS))
    var shell = SqlShell(workers=_WORKERS)
    for table in _names("tables/" + corpus, ".parquet"):
        var path = data_path("tables/" + corpus + "/" + table + ".parquet")
        register_parquet(ctx, table, path)
        shell.register_parquet(table, path)
    for name in cases:
        tally.cases += 1
        var text = read_data("cases/" + name + ".sql")
        var want = read_data("cases/" + name + ".tsv")
        var ordered = text.startswith("-- order: query\n")
        var query = _query_of(text)
        var rule = AnswerRule.of_case(query, is_reference_host())
        var old = _old(ctx, query, ordered, want, rule)
        var new = _new(shell, query, ordered, want, rule)
        var alike = new.text == old.text and new.refused == old.refused
        _hold_lists(name, "run_sql", old, refusals, differences, rule, tally)
        var gap = gaps.get(name)
        if gap:
            tally.gaps += 1
            if alike:
                tally.problems.append(
                    name + ": both paths " + new.says() + "; the gap is closed, so remove its line ("
                    + _GAPS + ": - " + name + "\t" + gap.value() + ")"
                )
            elif not new.refused or new.text != gap.value():
                tally.problems.append(
                    name + ": the shell " + new.says() + "; " + _GAPS + " lists " + gap.value()
                )
            continue
        if not alike:
            tally.problems.append(
                name + ": run_sql " + old.says() + "; the shell " + new.says()
                + "\n  run_sql's canonical text:\n" + old.text
                + "\n  the shell's canonical text:\n" + new.text
            )
        _hold_lists(name, "the shell", new, refusals, differences, rule, tally)
        if new.refused:
            tally.refused += 1
        elif new.file == "":
            tally.as_duckdb += 1
        else:
            tally.differing += 1


def _unnamed(file: String, listed: Dict[String, String], cases: Dict[String, Bool], mut tally: _Tally):
    """Each line of `listed` that names no case of the corpus."""
    for entry in listed.items():
        if entry.key not in cases:
            tally.problems.append(
                entry.key + ": " + file + " lists it, and the corpus has no such case (" + file + ": - "
                + entry.key + "\t" + entry.value + ")"
            )


def test_the_corpus_answers_alike() raises:
    var cases = _cases()
    var refusals = _list(_REFUSALS)
    var differences = _list(_DIFFERENCES)
    var gaps = _list(_GAPS)
    var known = Dict[String, Bool]()
    for name in cases:
        known[name] = True
    var tally = _Tally()
    _unnamed(_REFUSALS, refusals, known, tally)
    _unnamed(_DIFFERENCES, differences, known, tally)
    _unnamed(_GAPS, gaps, known, tally)
    var i = 0
    while i < len(cases):
        var corpus = String(cases[i].split("/")[0])
        var of_corpus = List[String]()
        while i < len(cases) and String(cases[i].split("/")[0]) == corpus:
            of_corpus.append(cases[i])
            i += 1
        _run_corpus(corpus, of_corpus, refusals, differences, gaps, tally)
    if len(tally.problems) > 0:
        var report = String(len(tally.problems)) + " problems over the corpus:\n"
        for p in tally.problems:
            report += p + "\n"
        # One short line per problem last: a failing test shows only the end
        # of its output.
        report += "In short:\n"
        for p in tally.problems:
            report += "  " + String(p.split("\n")[0]) + "\n"
        report += String(len(tally.problems)) + " problems over " + String(tally.cases) + " cases"
        raise Error(report)
    assert_equal(tally.cases, len(cases))
    assert_equal(tally.as_duckdb + tally.refused + tally.differing + tally.gaps, len(cases))
    assert_equal(tally.gaps, len(gaps))
    assert_true(tally.as_duckdb > 0, "the corpus holds no case answered as DuckDB")
    assert_true(tally.refused > 0, "the corpus holds no refused case")
    assert_true(tally.differing > 0, "the corpus holds no case answered otherwise than DuckDB")


def main() raises:
    var suite = TestSuite()
    suite.test[test_the_corpus_answers_alike]()
    suite^.run()
