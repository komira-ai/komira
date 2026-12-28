"""The linked census (`covcheck linked`): the lines that tests which load a
shared library run in the libraries compiled into it.

Such a test's linked run (tools/build/mojo/coverage_linked.bzl) names every
source by its repository path, so a line counts for the package that owns the
file, as in every other report. The census adds the linked runs of a change up
beside the reports of the changed libraries' own tests, and says per package
how many lines each side ran and how many only the linked tests did.

Information only: it holds nothing to a target, reads no hold and has no
finding, so it can fail on a malformed input and on nothing it measured.
"""

from covcheck.analyze import FORMAT_COBERTURA, Analysis, Input, Options, Sources, analyze
from covcheck.held import Held
from covcheck.jsonw import JsonOut
from covcheck.model import FileCov
from covcheck.paths import RepoFiles
from covcheck.stats import MODE_CENSUS
from covcheck.summary import md_code
from covcheck.text import basis_points, read_text, render_bp, split_on

comptime _TAB = 9
comptime _LF = 10


struct NamedReport(Copyable, Movable):
    """A coverage report: `name`, the run it is of, and `file`."""

    var name: String
    var file: String

    def __init__(out self, name: String, file: String):
        self.name = name
        self.file = file


struct LinkedRuns(Copyable, Movable):
    """What the build made for one census (`--runs`; `parse_linked_runs`)."""

    var libraries: List[String]
    # The repository path of each shared library's main source. A linked
    # report that names none of them measured no shared library.
    var mains: List[String]
    # The packages whose libraries are compiled into the shared libraries.
    var owners: List[String]
    # Import names compiled in with no source the build could attribute.
    var unattributed: List[String]
    var linked: List[NamedReport]
    var own: List[NamedReport]
    # Runs that did not build.
    var failed: List[String]

    def __init__(out self):
        self.libraries = List[String]()
        self.mains = List[String]()
        self.owners = List[String]()
        self.unattributed = List[String]()
        self.linked = List[NamedReport]()
        self.own = List[NamedReport]()
        self.failed = List[String]()


struct LinkedPackage(Copyable, Movable):
    """One package's lines: `found`, the executable ones; `own_hit`, those its
    own tests ran, -1 when no report of its own tests was given;
    `linked_hit`, those the linked tests ran; `linked_only`, those of them its
    own tests did not run; `hit`, those either ran."""

    var package: String
    var found: Int
    var own_hit: Int
    var linked_hit: Int
    var linked_only: Int
    var hit: Int

    def __init__(out self, package: String):
        self.package = package
        self.found = 0
        self.own_hit = -1
        self.linked_hit = 0
        self.linked_only = 0
        self.hit = 0


struct LinkedCensus(Copyable, Movable):
    """The census: `packages`, those a linked report names a source of, by
    name; `not_loaded`, the linked runs that measured no shared library;
    `no_record`, the owners no linked report names a source of."""

    var packages: List[LinkedPackage]
    var not_loaded: List[String]
    var no_record: List[String]

    def __init__(out self):
        self.packages = List[LinkedPackage]()
        self.not_loaded = List[String]()
        self.no_record = List[String]()


def parse_linked_runs(text: String, origin: String) raises -> LinkedRuns:
    """`text`, one record per line, its fields separated by a tab: `library
    LABEL`, `main PATH`, `owner PACKAGE`, `unattributed IMPORT`, `linked NAME
    FILE`, `own NAME FILE` or `failed NAME`. Raises naming the line for any
    other."""
    var out = LinkedRuns()
    var lines = split_on(text, _LF)
    for i in range(len(lines)):
        if lines[i].byte_length() == 0 and i == len(lines) - 1:
            break
        var f = split_on(lines[i], _TAB)
        var empty = False
        for k in range(len(f)):
            if f[k].byte_length() == 0:
                empty = True
        var report = f[0] == String("linked") or f[0] == String("own")
        if empty or len(f) != (3 if report else 2):
            raise Error(origin + String(":") + String(i + 1) + String(": not a record of linked runs"))
        if f[0] == String("linked"):
            out.linked.append(NamedReport(f[1], f[2]))
        elif report:
            out.own.append(NamedReport(f[1], f[2]))
        elif f[0] == String("library"):
            out.libraries.append(f[1])
        elif f[0] == String("main"):
            out.mains.append(f[1])
        elif f[0] == String("owner"):
            out.owners.append(f[1])
        elif f[0] == String("unattributed"):
            out.unattributed.append(f[1])
        elif f[0] == String("failed"):
            out.failed.append(f[1])
        else:
            raise Error(origin + String(":") + String(i + 1) + String(": unknown record '") + f[0] + String("'"))
    return out^


def read_reports(reports: List[NamedReport]) raises -> List[Input]:
    """The Cobertura reports `reports` names, read."""
    var out = List[Input]()
    for i in range(len(reports)):
        out.append(Input(String(FORMAT_COBERTURA), String(""), reports[i].file, read_text(reports[i].file)))
    return out^


def _measure(inputs: List[Input], repo: RepoFiles, sources: Sources) raises -> Analysis:
    var opts = Options()
    opts.mode = String(MODE_CENSUS)
    opts.target_bp = 0
    return analyze(inputs, List[Input](), repo, Held(), sources, opts)


def _names_any(text: String, paths: List[String]) -> Bool:
    for i in range(len(paths)):
        if text.find(String('filename="') + paths[i] + String('"')).or_else(-1) >= 0:
            return True
    return False


def _hits(a: Analysis) raises -> Dict[String, FileCov]:
    """The files a report of `a` named, by path."""
    var out = Dict[String, FileCov]()
    for i in range(len(a.files)):
        if not a.unmeasured[i]:
            out[a.files[i].path] = a.files[i].copy()
    return out^


def _ran(files: Dict[String, FileCov], path: String, line: Int) raises -> Bool:
    if path not in files:
        return False
    ref f = files[path]
    return f.hits.get(line, 0) > 0


def linked_census(
    runs: LinkedRuns, linked: List[Input], own: List[Input], repo: RepoFiles, sources: Sources
) raises -> LinkedCensus:
    """The census of `linked` and `own`, the texts of `runs.linked` and
    `runs.own` in their order. A package's executable lines are counted as
    `report` counts them (analyze.mojo), over both sides' reports. A report
    that names no `main` source is of a test that loaded no shared library:
    its run is listed, and its lines, which are those of the libraries linked
    into the test, are in no row."""
    var out = LinkedCensus()
    var loaded = List[Input]()
    var idle = List[Input]()
    for i in range(len(linked)):
        if _names_any(linked[i].text, runs.mains):
            loaded.append(linked[i].copy())
        else:
            idle.append(linked[i].copy())
            out.not_loaded.append(runs.linked[i].name)
    # Read for its checks only: a path of no repository file is refused here too.
    _ = _measure(idle, repo, sources)
    var both = loaded.copy()
    for i in range(len(own)):
        both.append(own[i].copy())
    var all = _measure(both, repo, sources)
    var linked_files = _hits(_measure(loaded, repo, sources))
    var own_an = _measure(own, repo, sources)
    var own_files = _hits(own_an)
    # The packages the report of a test that loaded one names a source of.
    var named = Dict[String, Bool]()
    for i in range(len(all.files)):
        if all.files[i].path in linked_files:
            named[all.file_packages[i]] = True
    var at = Dict[String, Int]()
    for i in range(len(all.packages)):
        var pkg = all.packages[i].package
        if pkg not in named:
            continue
        at[pkg] = len(out.packages)
        var p = LinkedPackage(pkg)
        if own_an.package_index(pkg) >= 0:
            p.own_hit = 0
        out.packages.append(p^)
    for i in range(len(all.files)):
        if all.file_packages[i] not in at:
            continue
        ref p = out.packages[at[all.file_packages[i]]]
        ref f = all.files[i]
        for e in f.hits.items():
            var by_own = _ran(own_files, f.path, e.key)
            var by_linked = _ran(linked_files, f.path, e.key)
            p.found += 1
            if by_own:
                p.own_hit += 1
            if by_linked:
                p.linked_hit += 1
                if not by_own:
                    p.linked_only += 1
            if by_own or by_linked:
                p.hit += 1
    for i in range(len(runs.owners)):
        if runs.owners[i] not in named:
            out.no_record.append(runs.owners[i])
    return out^


def _share(hit: Int, found: Int) -> String:
    if found == 0:
        return String("n/a")
    return render_bp(basis_points(hit, found)) + String(" (") + String(hit) + String("/") + String(found) + String(")")


def _bullets(title: String, names: List[String]) -> String:
    if len(names) == 0:
        return String("")
    var s = String("\n") + title + String("\n\n")
    for i in range(len(names)):
        s += String("- ") + md_code(names[i]) + String("\n")
    return s^


def linked_summary(c: LinkedCensus, runs: LinkedRuns) -> String:
    """The census as Markdown: a row per package, then what it leaves out."""
    var s = String("## Linked tests (information, no threshold)\n\n")
    s += String("Lines that tests which load a shared library run in the libraries compiled into it: ")
    s += String(len(runs.linked)) + String(" linked run(s)")
    for i in range(len(runs.libraries)):
        s += (String(" of ") if i == 0 else String(", ")) + md_code(runs.libraries[i])
    s += String(".\n")
    if len(c.packages) > 0:
        s += String("\n| package | own tests | linked tests | only linked tests | together |\n|---|---|---|---|---|\n")
        for i in range(len(c.packages)):
            ref p = c.packages[i]
            var own = String("not measured here") if p.own_hit < 0 else _share(p.own_hit, p.found)
            # Without the package's own reports nothing says a line is the linked tests' alone.
            var only = String("-") if p.own_hit < 0 else String(p.linked_only)
            s += String("| ") + md_code(p.package) + String(" | ") + own + String(" | ") + _share(p.linked_hit, p.found)
            s += String(" | ") + only + String(" | ") + _share(p.hit, p.found) + String(" |\n")
    s += _bullets(String("Runs that did not build, so their lines are in no row:"), runs.failed)
    s += _bullets(String("Linked runs that measured no shared library (the test loaded none):"), c.not_loaded)
    s += _bullets(String("Packages compiled in, with no line in any linked run:"), c.no_record)
    s += _bullets(String("Libraries compiled in whose sources the build does not attribute:"), runs.unattributed)
    return s^


def _strings(mut j: JsonOut, key: String, xs: List[String]):
    j.key(key)
    j.begin_array()
    for i in range(len(xs)):
        j.item()
        j.str_value(xs[i])
    j.end_array()


def linked_json(c: LinkedCensus, runs: LinkedRuns) -> String:
    """The census as JSON; `own_hit` is null for a package whose own tests gave
    no report, and so is `linked_only`."""
    var j = JsonOut()
    j.begin_object()
    j.field_int(String("linked_reports"), len(runs.linked))
    j.field_int(String("own_reports"), len(runs.own))
    j.key(String("packages"))
    j.begin_array()
    for i in range(len(c.packages)):
        ref p = c.packages[i]
        j.item()
        j.begin_object()
        j.field_str(String("package"), p.package)
        j.field_int(String("line_found"), p.found)
        j.field_opt(String("own_hit"), p.own_hit)
        j.field_int(String("linked_hit"), p.linked_hit)
        j.field_opt(String("linked_only"), p.linked_only if p.own_hit >= 0 else -1)
        j.field_int(String("line_hit"), p.hit)
        j.end_object()
    j.end_array()
    _strings(j, String("libraries"), runs.libraries)
    _strings(j, String("failed"), runs.failed)
    _strings(j, String("not_loaded"), c.not_loaded)
    _strings(j, String("no_record"), c.no_record)
    _strings(j, String("unattributed"), runs.unattributed)
    j.end_object()
    return j.text()
