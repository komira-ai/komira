# =============================================================================
# A slice of the SQL conformance corpus: run_sql and the shell answer alike
# =============================================================================
#
# The differential test of the SQL split over a slice of the conformance corpus
# (src/tests/conformance/komira_sql_conformance). The slice is the first 200
# cases in byte order of `<corpus>/<case>`, the order the corpus's runners
# read the cases in: corpora by name, and each corpus's cases by name (`/`
# sorts before every character a corpus or case name holds, so the two orders
# agree). Each case runs twice over its corpus's tables as Parquet:
#
# - the old path: sql_run's `run_sql` in this process: the case is bound here
#   against sql_run's own catalog, with the tables registered, and the plan
#   runs with sdk_exec's run_plan_with;
# - the new path: a `SqlShell` with the same tables, which binds and encodes
#   the case here and runs the plan bytes through libkomira's plan door.
#
# A case's query is its lines but the comment lines, each trimmed, joined with
# a space (the runners' rule, so a parse refusal's place reads line 1). Both
# paths run with the same worker count, each corpus on a fresh context and a
# fresh shell.
#
# The answers must be the same bytes: the canonical text of each result
# (komira_plan_harness: the schema line, then one line per row), its row
# lines sorted when the case's first line is `-- order: rows`. A refusal must
# be the same text, `<step>: <reason>`, built from run_sql's refusal as
# libkomira's SQL call builds it. And the new path is held to the corpus's
# refusal list as every runner is: a slice case listed in `refusals.tsv` is
# refused with its line word for word, and a case the shell refuses is listed.
#
# What the test proves:
#   * test_the_slice_answers_alike: the slice holds 200 cases; every one is
#     answered with the same canonical text, or refused with the same text,
#     by both paths; the shell's refusals are exactly the slice's lines of
#     refusals.tsv; and the slice holds both answers and refusals. Catches a
#     binder, encoder or plan door change that alters a case's answer or its
#     refusal on one path only.
from std.collections import Dict
from std.os import listdir
from std.testing import TestSuite, assert_equal, assert_true

from arrow.schema import RecordBatch
from arrow.table import Table
from komira_plan_harness import CanonPolicy, render_batch, render_table
from runtime_paths import data_path, read_data
from sdk_exec.engine_options import EngineOptions
from sql_run.sql_run import SqlEngine, register_parquet, run_sql
from sql_shell import SqlShell

comptime SLICE = 200
"""The cases the slice takes, from the first in byte order."""
comptime _WORKERS = 2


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


def _slice() raises -> List[String]:
    """The first SLICE cases, `<corpus>/<case>`, in byte order."""
    var out = List[String]()
    for corpus in _names("cases", ""):
        for stem in _names("cases/" + corpus, ".sql"):
            if len(out) == SLICE:
                return out^
            out.append(corpus + "/" + stem)
    return out^


def _refusals() raises -> Dict[String, String]:
    """refusals.tsv: `<corpus>/<case>` to its refusal text."""
    var out = Dict[String, String]()
    for line in read_data("refusals.tsv").split("\n"):
        var l = String(line)
        if l == "" or l.startswith("#"):
            continue
        var tab = l.find("\t").or_else(-1)
        out[String(l[byte = 0 : tab])] = String(l[byte = tab + 1 : l.byte_length()])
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


def _batch_text(batch: RecordBatch, ordered: Bool) -> String:
    try:
        return _canonical(render_batch(batch, CanonPolicy.total()).to_text(), ordered)
    except e:
        return "unrenderable " + String(e)


def _table_text(table: Table, ordered: Bool) -> String:
    try:
        return _canonical(render_table(table, CanonPolicy.total()).to_text(), ordered)
    except e:
        return "unrenderable " + String(e)


struct _Tally(Movable):
    var answered: Int
    var refused: Int
    var problems: List[String]

    def __init__(out self):
        self.answered = 0
        self.refused = 0
        self.problems = List[String]()


def _run_corpus(
    corpus: String, cases: List[String], listed: Dict[String, String], mut tally: _Tally
) raises:
    """Run the slice's `cases` of `corpus` through both paths, each on a fresh
    context and shell with the corpus's tables."""
    var ctx = SqlEngine(EngineOptions(worker_count=_WORKERS))
    var shell = SqlShell(workers=_WORKERS)
    for table in _names("tables/" + corpus, ".parquet"):
        var path = data_path("tables/" + corpus + "/" + table + ".parquet")
        register_parquet(ctx, table, path)
        shell.register_parquet(table, path)
    for name in cases:
        var text = read_data("cases/" + name + ".sql")
        var ordered = text.startswith("-- order: query\n")
        var query = _query_of(text)
        var old = run_sql(ctx, query)
        var old_text: String
        if old.refusal:
            ref r = old.refusal.value()
            var reason = r.reason
            if ctx.parse_position:
                reason += " at " + String(ctx.parse_position.value())
            old_text = "refused " + r.step + ": " + reason
        else:
            old_text = _batch_text(old.batches[0], ordered)
        var new_text: String
        var new_refused = False
        try:
            var table = shell.run(query)
            new_text = _table_text(table, ordered)
        except e:
            new_text = "refused " + e.message
            new_refused = True
        if new_text != old_text:
            tally.problems.append(
                name + ": run_sql gave\n" + old_text + "\n  the shell gave\n" + new_text
            )
        var listing = listed.get(name)
        if new_refused:
            tally.refused += 1
            if not listing:
                tally.problems.append(name + ": refused, and refusals.tsv does not list it: " + new_text)
            elif "refused " + listing.value() != new_text:
                tally.problems.append(
                    name + ": refusals.tsv lists\n" + listing.value() + "\n  the shell gave\n" + new_text
                )
        else:
            tally.answered += 1
            if listing:
                tally.problems.append(name + ": answered, and refusals.tsv lists " + listing.value())


def test_the_slice_answers_alike() raises:
    var slice = _slice()
    assert_equal(len(slice), SLICE)
    var listed = _refusals()
    var tally = _Tally()
    var i = 0
    while i < len(slice):
        var corpus = String(slice[i].split("/")[0])
        var cases = List[String]()
        while i < len(slice) and String(slice[i].split("/")[0]) == corpus:
            cases.append(slice[i])
            i += 1
        _run_corpus(corpus, cases, listed, tally)
    if len(tally.problems) > 0:
        var report = String(len(tally.problems)) + " of the slice's cases differ:\n"
        for p in tally.problems:
            report += p + "\n"
        raise Error(report)
    assert_equal(tally.answered + tally.refused, SLICE)
    assert_true(tally.answered > 0, "the slice holds no answered case")
    assert_true(tally.refused > 0, "the slice holds no refused case")


def main() raises:
    var suite = TestSuite()
    suite.test[test_the_slice_answers_alike]()
    suite^.run()
