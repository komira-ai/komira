# =============================================================================
# unresolved_report -- the references of a sample of Zig files, resolved and
#   unresolved, as a table.
# =============================================================================
#
# The program behind `:buildrules_unresolved` (zig_sample.bzl):
#
#   unresolved_report --dir <dir> --prefix <prefix> --out <file>
#
# `<dir>/files.txt` names the files, one path per line. Each file is read from
# `<dir>/<path>` and indexed as `<prefix><path>`, all of them as one set
# (zig_index_files), and `<file>` receives zig_unresolved_report's table. A
# missing flag, a file that cannot be read or a file the indexer refuses ends
# the program with an error naming it, so the build action fails.

from std.sys import argv

from scip_zig import ZigSource, zig_index_files, zig_unresolved_report


def _flag(name: String) raises -> String:
    var args = argv()
    for i in range(1, len(args) - 1):
        if String(args[i]) == name:
            return String(args[i + 1])
    raise Error("unresolved_report: missing " + name + " <value>")


def main() raises:
    var dir = _flag("--dir")
    var prefix = _flag("--prefix")
    var out = _flag("--out")
    var listing = String()
    with open(dir + "/files.txt", "r") as f:
        listing = f.read()
    var sources = List[ZigSource]()
    for raw in listing.split("\n"):
        var path = String(raw)
        if path.byte_length() == 0:
            continue
        with open(dir + "/" + path, "r") as f:
            sources.append(ZigSource(prefix + path, f.read()))
    var indexes = zig_index_files(sources)
    with open(out, "w") as f:
        f.write(zig_unresolved_report(indexes))
