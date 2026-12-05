# =============================================================================
# report_cli -- the command line of the unresolved_report program: a sample
#   of Zig files read from a directory, indexed as one set, and its table of
#   references written to a file.
# =============================================================================
#
#   unresolved_report --dir <dir> --prefix <prefix> --out <file>
#
# `<dir>/files.txt` names the files, one path per line (empty lines are
# skipped). Each file is read from `<dir>/<path>` and indexed as
# `<prefix><path>`, all of them as one set (zig_index_files), and `<file>`
# receives zig_unresolved_report's table. A missing flag, a file that cannot
# be read or a file the indexer refuses raises an error naming it, so the
# program, and the build action that runs it, fails.
# `unresolved_report/main.mojo` only passes its arguments to
# run_unresolved_report.

from .references import ZigSource, zig_index_files, zig_unresolved_report

comptime _PROGRAM: String = "unresolved_report"


def _flag(args: List[String], name: String) raises -> String:
    """The value after the first `name` in `args`."""
    for i in range(len(args) - 1):
        if args[i] == name:
            return args[i + 1]
    raise Error(_PROGRAM + ": missing " + name + " <value>")


def _read(path: String) raises -> String:
    try:
        with open(path, "r") as f:
            return f.read()
    except e:
        raise Error(_PROGRAM + ": cannot read " + path + ": " + String(e))


def run_unresolved_report(args: List[String]) raises:
    """Run unresolved_report with `args`, the command line after the program
    name: `--dir <dir> --prefix <prefix> --out <file>`.

    Raises:
        An Error beginning `unresolved_report: ` for a missing flag (`missing
        --dir <value>`) or a file it cannot read (`cannot read <path>: ...`);
        what zig_index_files raises for a file of the set.
    """
    var dir = _flag(args, "--dir")
    var prefix = _flag(args, "--prefix")
    var out = _flag(args, "--out")
    var sources = List[ZigSource]()
    for raw in _read(dir + "/files.txt").split("\n"):
        var path = String(raw)
        if path.byte_length() == 0:
            continue
        sources.append(ZigSource(prefix + path, _read(dir + "/" + path)))
    var table = zig_unresolved_report(zig_index_files(sources))
    with open(out, "w") as f:
        f.write(table)
