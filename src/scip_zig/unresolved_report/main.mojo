# =============================================================================
# unresolved_report -- the program behind `:buildrules_unresolved`
#   (zig_sample.bzl); its flags and what it writes are in report_cli.mojo.
# =============================================================================

from std.sys import argv

from scip_zig import run_unresolved_report


def main() raises:
    var raw = argv()
    var args = List[String]()
    for i in range(1, len(raw)):
        args.append(String(raw[i]))
    run_unresolved_report(args)
