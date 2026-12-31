# =============================================================================
# corpus_runner/judge.mojo -- an outcome of a case against the lists
# =============================================================================
#
# What a case did (`Outcome`: answered as DuckDB, refused, answered otherwise,
# or a run that failed) is held to the lists (`Lists`). A case is held to
# exactly one of: DuckDB's answer, with no line in either corpus list; its
# line in the corpus's refusals.tsv, the refusal word for word; its line in
# the corpus's differences.tsv, how its answer differs. A case the shell's
# gap list (corpus_gaps.tsv) names is held to the shell's refusal in that
# list instead: the corpus's lists hold what the engine's run_sql does with
# it, which the shell does not yet do. A gap case the shell does as the
# corpus's lists say (an answer they hold, or a refusal with their text) is a
# closed gap: a problem whose change removes the gap's line.
#
# A held case is counted in its bucket of the `Report`. Anything else is a
# problem, one line naming the case, what it did and what the lists hold;
# the report also gains each line to add to (`+`) or remove from (`-`) a list
# so the lists would hold the run. A failed run is a problem that changes no
# list: it is never taken for a refusal. A line naming a case its corpus does
# not hold (`lines_of_no_case`) or a corpus that is not run (`stray_lines`)
# is a problem with its line to remove. `assert_held` fails with every
# problem and every change, the changes last.
# =============================================================================

from std.collections import Dict

from .corpus import Corpus

comptime REFUSALS = "refusals.tsv"
"""The corpus's list of the cases komira refuses, by its file name."""
comptime DIFFERENCES = "differences.tsv"
"""The corpus's list of the cases komira answers otherwise than DuckDB."""
comptime GAPS = "corpus_gaps.tsv"
"""The shell's list of the cases it refuses where the engine's run_sql does
what the corpus's lists say."""

comptime OUTCOME_ANSWERED = 0
"""The answer, written as the corpus writes DuckDB's, equals the committed
one."""
comptime OUTCOME_REFUSED = 1
"""The shell refused the case at a step: `text` is its message."""
comptime OUTCOME_DIFFERS = 2
"""The answer differs from the committed one: `text` is how."""
comptime OUTCOME_FAILED = 3
"""The case did not run to an answer or a refusal: `text` says why."""


struct Outcome(Copyable, Movable):
    """What one case did: one of the `OUTCOME_*` kinds and its text (empty
    for an answer as DuckDB's)."""

    var kind: Int
    var text: String

    def __init__(out self, kind: Int, var text: String):
        self.kind = kind
        self.text = text^

    @staticmethod
    def answered() -> Outcome:
        return Outcome(OUTCOME_ANSWERED, String(""))

    @staticmethod
    def refused(message: String) -> Outcome:
        return Outcome(OUTCOME_REFUSED, message)

    @staticmethod
    def differs(difference: String) -> Outcome:
        return Outcome(OUTCOME_DIFFERS, difference)

    @staticmethod
    def failed(why: String) -> Outcome:
        return Outcome(OUTCOME_FAILED, why)

    def what(self) -> String:
        """What the case did, as a problem says it."""
        if self.kind == OUTCOME_ANSWERED:
            return String("answered as DuckDB")
        if self.kind == OUTCOME_REFUSED:
            return "refused: " + self.text
        if self.kind == OUTCOME_DIFFERS:
            return "the answer differs from DuckDB's: " + self.text
        return self.text


struct Lists(Copyable, Movable):
    """The lists a run reads, each `<corpus>/<case>` to its text: the
    corpus's refusals and differences, and the shell's gaps."""

    var refusals: Dict[String, String]
    var differences: Dict[String, String]
    var gaps: Dict[String, String]

    def __init__(out self):
        """Three empty lists."""
        self.refusals = Dict[String, String]()
        self.differences = Dict[String, String]()
        self.gaps = Dict[String, String]()

    def __init__(
        out self,
        var refusals: Dict[String, String],
        var differences: Dict[String, String],
        var gaps: Dict[String, String],
    ):
        self.refusals = refusals^
        self.differences = differences^
        self.gaps = gaps^


struct Change(Copyable, Movable, Writable):
    """A line a list must gain (`+`) or lose (`-`) to hold what a run
    measured. Written as `<file>: <op> <line>`."""

    var file: String
    var op: String
    var line: String

    def __init__(out self, var file: String, var op: String, var line: String):
        self.file = file^
        self.op = op^
        self.line = line^

    def write_to[W: Writer](self, mut writer: W):
        writer.write(self.file, ": ", self.op, " ", self.line)


struct Report(Movable):
    """What a run did: the cases held in each way, in the order they ran,
    and every problem and change."""

    var answered: List[String]
    var refused: List[String]
    var differs: List[String]
    var gaps: List[String]
    """The cases the gap list names that the shell refused with its line."""
    var problems: List[String]
    var changes: List[Change]

    def __init__(out self):
        self.answered = List[String]()
        self.refused = List[String]()
        self.differs = List[String]()
        self.gaps = List[String]()
        self.problems = List[String]()
        self.changes = List[Change]()


struct _Line(Copyable, Movable):
    """A line of a list for one case: the list's file and the text."""

    var file: String
    var text: String

    def __init__(out self, var file: String, var text: String):
        self.file = file^
        self.text = text^


def _listed(key: String, lists: Lists) -> List[_Line]:
    """The corpus lists' lines for `key`: refusals.tsv's, then
    differences.tsv's."""
    var out = List[_Line]()
    var r = lists.refusals.get(key)
    if r:
        out.append(_Line(String(REFUSALS), r.value()))
    var d = lists.differences.get(key)
    if d:
        out.append(_Line(String(DIFFERENCES), d.value()))
    return out^


def _line_of(outcome: Outcome) -> Optional[_Line]:
    """The corpus list line `outcome` needs: none for an answer as DuckDB's."""
    if outcome.kind == OUTCOME_REFUSED:
        return _Line(String(REFUSALS), outcome.text)
    if outcome.kind == OUTCOME_DIFFERS:
        return _Line(String(DIFFERENCES), outcome.text)
    return None


def _same(listed: _Line, needed: Optional[_Line]) -> Bool:
    if not needed:
        return False
    return listed.file == needed.value().file and listed.text == needed.value().text


def _against_lists(key: String, outcome: Outcome, listed: List[_Line], mut changes: List[Change]) -> Bool:
    """Whether the corpus lists hold exactly `outcome`'s line for `key` (no
    line for an answer as DuckDB's); if not, the changes that make them, the
    removals first, into `changes`."""
    var needed = _line_of(outcome)
    var matched = False
    for l in listed:
        if _same(l, needed):
            matched = True
        else:
            changes.append(Change(l.file, "-", key + "\t" + l.text))
    if needed and not matched:
        changes.append(Change(needed.value().file, "+", key + "\t" + needed.value().text))
    return len(changes) == 0


def _holds(listed: List[_Line]) -> String:
    """What the corpus lists hold for a case, as a problem says it."""
    if len(listed) == 0:
        return String("no list holds it")
    var out = String("")
    for l in listed:
        if out != "":
            out += "; "
        out += l.file + " lists " + l.text
    return out^


def judge(mut report: Report, key: String, outcome: Outcome, lists: Lists):
    """Record in `report` how `outcome`, what the case `key`
    (`<corpus>/<case>`) did, stands against `lists`: counted when held, else
    a problem and the changes to the lists that would hold it."""
    if outcome.kind == OUTCOME_FAILED:
        report.problems.append(key + ": " + outcome.what())
        return
    var listed = _listed(key, lists)
    var changes = List[Change]()
    var held = _against_lists(key, outcome, listed, changes)
    var gap = lists.gaps.get(key)
    if gap:
        ref g = gap.value()
        if held:
            # The shell does what the corpus's lists say (it answers, or
            # refuses with the listed text): the gap is closed.
            report.problems.append(
                key + ": " + outcome.what() + ", as the corpus's lists hold it; " + GAPS + " lists " + g
            )
            report.changes.append(Change(String(GAPS), "-", key + "\t" + g))
            return
        if outcome.kind == OUTCOME_REFUSED and outcome.text == g:
            report.gaps.append(key)
            return
        report.problems.append(key + ": " + outcome.what() + "; " + GAPS + " lists " + g)
        report.changes.append(Change(String(GAPS), "-", key + "\t" + g))
        if outcome.kind == OUTCOME_REFUSED:
            # Still a gap, with another refusal: the gap's line changes.
            report.changes.append(Change(String(GAPS), "+", key + "\t" + outcome.text))
        else:
            report.changes.extend(changes^)
        return
    if held:
        if outcome.kind == OUTCOME_ANSWERED:
            report.answered.append(key)
        elif outcome.kind == OUTCOME_REFUSED:
            report.refused.append(key)
        else:
            report.differs.append(key)
        return
    report.problems.append(key + ": " + outcome.what() + "; " + _holds(listed))
    report.changes.extend(changes^)


def _no_case_lines(file: String, list: Dict[String, String], corpus: Corpus, mut report: Report):
    var head = corpus.name + "/"
    for entry in list.items():
        if not entry.key.startswith(head):
            continue
        var name = String(entry.key[byte = head.byte_length() : entry.key.byte_length()])
        var found = False
        for c in corpus.cases:
            if c.name == name:
                found = True
                break
        if not found:
            report.problems.append(entry.key + ": listed in " + file + ", and the corpus has no such case")
            report.changes.append(Change(file, "-", entry.key + "\t" + entry.value))


def lines_of_no_case(corpus: Corpus, lists: Lists, mut report: Report):
    """A problem, with the line to remove, for each line of the three lists
    naming a case of `corpus` that the corpus does not hold."""
    _no_case_lines(String(REFUSALS), lists.refusals, corpus, report)
    _no_case_lines(String(DIFFERENCES), lists.differences, corpus, report)
    _no_case_lines(String(GAPS), lists.gaps, corpus, report)


def _stray(file: String, list: Dict[String, String], corpora: List[String], mut report: Report):
    for entry in list.items():
        var slash = entry.key.find("/").or_else(-1)
        var corpus = String(entry.key[byte = 0 : slash])
        var found = False
        for c in corpora:
            if c == corpus:
                found = True
                break
        if not found:
            report.problems.append(entry.key + ": listed in " + file + ", and there is no corpus " + corpus)
            report.changes.append(Change(file, "-", entry.key + "\t" + entry.value))


def stray_lines(lists: Lists, corpora: List[String], mut report: Report):
    """A problem, with the line to remove, for each line of the three lists
    naming a corpus that is not one of `corpora`, whose cases no run reads,
    so no run would see the line go stale."""
    _stray(String(REFUSALS), lists.refusals, corpora, report)
    _stray(String(DIFFERENCES), lists.differences, corpora, report)
    _stray(String(GAPS), lists.gaps, corpora, report)


def assert_held(report: Report) raises:
    """Return when `report` holds no problem.

    Raises:
        Error naming every problem, then every change to the lists that
        would make them hold the run, one per line (`<file>: + <line>` or
        `<file>: - <line>`): what to apply to the lists after a change to the
        shell or the engine.
    """
    if len(report.problems) == 0:
        return
    var message = String(len(report.problems)) + " problem(s):"
    for p in report.problems:
        message += "\n" + p
    message += "\n" + String(len(report.changes)) + " change(s) to the lists:"
    for c in report.changes:
        message += "\n" + String(c)
    raise Error(message)
