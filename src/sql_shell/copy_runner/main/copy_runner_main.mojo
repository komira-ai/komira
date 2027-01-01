# The copy_runner program: it reads its flags and the cases file and forwards
# to copy_runner.run_copy_cases (copy_runner/__init__.mojo says what a case is).
#
#   copy_runner_main --libkomira <file> --cases <cases.sql> --input-dir <dir> --out-dir <dir>
#
# It creates `<out-dir>`, runs the cases through one `SqlShell` over the
# libkomira at `--libkomira` with two workers and writes
# `<out-dir>/counts.tsv`. A missing flag, or any error of run_copy_cases,
# ends the program with that error, so the build action fails.

from std.os import makedirs
from std.sys import argv

from copy_runner import run_copy_cases
from sql_shell import SqlShell


def _flag(name: String) raises -> String:
    var args = argv()
    for i in range(1, len(args) - 1):
        if String(args[i]) == name:
            return String(args[i + 1])
    raise Error("copy_runner: missing " + name + " <value>")


def main() raises:
    var libkomira = _flag("--libkomira")
    var cases = _flag("--cases")
    var inputs = _flag("--input-dir")
    var out = _flag("--out-dir")
    makedirs(out, exist_ok=True)
    var text = String()
    with open(cases, "r") as f:
        text = f.read()
    var shell = SqlShell(libkomira, workers=2)
    var counts = run_copy_cases(shell, text, inputs, out)
    with open(out + "/counts.tsv", "w") as f:
        f.write(counts)
