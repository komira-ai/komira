# =============================================================================
# copy_runner -- run each COPY line of a cases file through the SQL shell
# =============================================================================
#
# What the `:copy_komira` build action runs (through the program
# `copy_runner_main`, main/copy_runner_main.mojo) to write the Parquet, CSV
# and JSON files (and the directories of a partitioned COPY) DuckDB reads
# back (`:copy_readback_oracle`, `test_copy_readback_duckdb`).
#
# `run_copy_cases(shell, cases, input_dir, out_dir)` takes the text of a
# cases file. Every line of it that starts with `COPY (` is one statement,
# ending with `;`. Before it runs, each `read_csv('<name>` becomes
# `read_csv('<input_dir>/<name>` (and `read_parquet('<name>` likewise) and
# its destination `TO '<file>` becomes `TO '<out_dir>/<file>`. The lines run
# in order through `shell` (each bound and encoded in this process, the plan
# bytes run by libkomira's plan door), so nothing here compiles the engine.
# It returns the text of `counts.tsv`: a header `case<TAB>count`, then each
# case's name (the destination's file name up to its first `.`) and the
# `Count` it answered. A line whose destination has no extension raises
# `copy_runner: no destination with an extension in: <line>`, and a refused
# line raises `copy_runner: <case> refused: <the shell's refusal>`, so the
# build action fails naming it.

from arrow.table import Table
from sql_shell import SqlShell


def run_copy_cases(
    mut shell: SqlShell, cases: String, input_dir: String, out_dir: String
) raises -> String:
    """Runs every `COPY (` line of `cases` through `shell`, its inputs read
    from `input_dir` and its destination written under `out_dir`, and returns
    the text of `counts.tsv`; raises naming the first line refused."""
    var counts = String("case\tcount\n")
    for raw in cases.split("\n"):
        var line = String(String(raw).strip())
        if not line.startswith("COPY ("):
            continue
        var to = line.rfind(") TO '").or_else(-1)
        var end = line.find("'", to + 6).or_else(-1) if to >= 0 else -1
        var dot = line.find(".", to + 6).or_else(-1) if to >= 0 else -1
        if to < 0 or dot < 0 or end < dot:
            raise Error("copy_runner: no destination with an extension in: " + line)
        var name = String(line[byte = to + 6 : dot])
        var sql = line.replace("read_csv('", "read_csv('" + input_dir + "/")
        sql = sql.replace("read_parquet('", "read_parquet('" + input_dir + "/")
        sql = sql.replace(") TO '", ") TO '" + out_dir + "/")
        var answer: Table
        try:
            answer = shell.run(sql)
        except e:
            raise Error("copy_runner: " + name + " refused: " + e.message)
        var batch = answer^.to_record_batch()
        var n = batch.column_at(0).as_primitive[DType.int64]().get(0)
        counts += name + "\t" + String(n) + "\n"
    return counts^
