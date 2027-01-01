# =============================================================================
# copy_runner -- run each COPY line of a cases file through the SQL shell
# =============================================================================
#
# The program behind the `:copy_komira` build action, which writes the
# Parquet, CSV and JSON files (and the directories of a partitioned COPY)
# DuckDB reads back (`:copy_readback_oracle`, `test_copy_readback_duckdb`).
#
#   copy_runner --libkomira <file> --cases <cases.sql> --input-dir <dir> --out-dir <dir>
#
# Every line of the cases file that starts with `COPY (` is one statement,
# ending with `;`. Before it runs, each `read_csv('<name>` becomes
# `read_csv('<input-dir>/<name>` (and `read_parquet('<name>` likewise) and its
# destination `TO '<file>` becomes
# `TO '<out-dir>/<file>`. The program creates `<out-dir>`, runs the lines in
# order through one `SqlShell` over the libkomira at `--libkomira` (each line
# bound and encoded in this process, the plan bytes run by libkomira's plan
# door with two workers), so it compiles none of the engine, and writes
# `<out-dir>/counts.tsv`: a header
# `case<TAB>count`, then each case's name (the destination's file name up to
# its first `.`) and the `Count` it answered. A refused line, a missing flag
# or a line whose destination has no extension ends the program with an
# error naming it, so the build action fails.

from std.os import makedirs
from std.sys import argv

from arrow.table import Table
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
    var counts = String("case\tcount\n")
    var shell = SqlShell(libkomira, workers=2)
    for raw in text.split("\n"):
        var line = String(String(raw).strip())
        if not line.startswith("COPY ("):
            continue
        var to = line.rfind(") TO '").or_else(-1)
        var end = line.find("'", to + 6).or_else(-1) if to >= 0 else -1
        var dot = line.find(".", to + 6).or_else(-1) if to >= 0 else -1
        if to < 0 or dot < 0 or end < dot:
            raise Error("copy_runner: no destination with an extension in: " + line)
        var name = String(line[byte = to + 6 : dot])
        var sql = line.replace("read_csv('", "read_csv('" + inputs + "/")
        sql = sql.replace("read_parquet('", "read_parquet('" + inputs + "/")
        sql = sql.replace(") TO '", ") TO '" + out + "/")
        var answer: Table
        try:
            answer = shell.run(sql)
        except e:
            raise Error("copy_runner: " + name + " refused: " + e.message)
        var batch = answer^.to_record_batch()
        var n = batch.column_at(0).as_primitive[DType.int64]().get(0)
        counts += name + "\t" + String(n) + "\n"
    with open(out + "/counts.tsv", "w") as f:
        f.write(counts)
