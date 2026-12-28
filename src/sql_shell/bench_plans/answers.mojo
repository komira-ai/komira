# DuckDB's answers to the h2o queries over the tiny h2o data the plan writer
# generates, recorded as signatures in bench_duckdb's reference text (the
# format //src/tpch_answers writes for TPC-H), and the program that records
# them:
#
#   bench_h2o_answers --duckdb FILE --data-dir DIR --out FILE
#
# `--data-dir` is the writer's `data/` directory. The pinned DuckDB runs on one
# thread, so the sums of doubles do not depend on the worker, over views named
# as the queries name the tables. No h2o query has a top-level ORDER BY, so a
# record holds no order keys. A query that DuckDB refuses or that returns no
# rows ends the run naming it: an answer with no rows records no columns and
# would check nothing.

from std.os.path import realpath
from std.pathlib import Path

from bench_corpus import suite
from bench_duckdb import (
    DuckDbSession,
    DuckDbTransport,
    ReferenceAnswer,
    format_reference,
    open_pinned,
    signature_of,
)
from tpch_answers import register_tables

from bench_plan_index import H2O_GROUPS, H2O_ROWS, H2O_SEED, h2o_bindings

comptime _GIB: Int = 1024 * 1024 * 1024
comptime _MEMORY_GIB: Int = 2


def h2o_answers_text[
    T: DuckDbTransport
](mut session: DuckDbSession[T], data_dir: String, duckdb_version: String) raises -> String:
    """The recorded answers of every h2o query over the files of `data_dir`,
    after a header of comment lines naming the corpus, the DuckDB release and
    the size of the data.

    Raises:
        Error: a query DuckDB refuses (naming it, with DuckDB's text) or one
            that returns no rows.
    """
    var corpus = suite(String("h2o"))
    var out = (
        String("# suite ") + corpus.id + String(" sha256 ") + corpus.sha256() + String("\n")
        + String("# duckdb ") + duckdb_version + String("\n")
        + String("# data ") + String(H2O_ROWS) + String(" rows, ") + String(H2O_GROUPS)
        + String(" groups, seed ") + String(H2O_SEED) + String("\n")
    )
    var registered = String("")
    for i in range(len(corpus.queries)):
        ref q = corpus.queries[i]
        if q.dataset != registered:
            var tables = h2o_bindings(data_dir, q.dataset)
            var names = List[String]()
            var paths = List[String]()
            for t in range(len(tables)):
                names.append(tables[t].name.copy())
                paths.append(tables[t].path.copy())
            register_tables(session, names, paths)
            registered = q.dataset.copy()
        var fetched = session.fetch(q.text)
        if not fetched.ok():
            raise Error(String("duckdb refused ") + q.key() + String(": ") + fetched.error)
        if fetched.rows.row_count() == 0:
            raise Error(q.key() + String(" returned no rows over the h2o data: its answer would check nothing"))
        var answer = ReferenceAnswer(q.key())
        answer.signature = signature_of(fetched.rows)
        out += format_reference(answer)
    return out^


def run_h2o_answers(args: List[String]) raises -> String:
    """Parse `args` (`--duckdb FILE --data-dir DIR --out FILE`), record the
    answers and write them to the file; one line saying what was written. An
    existing file is never replaced."""
    var duckdb = String("")
    var data_dir = String("")
    var out = String("")
    var i = 0
    while i < len(args):
        if i + 1 >= len(args):
            raise Error(args[i] + " needs a value")
        if args[i] == "--duckdb":
            duckdb = args[i + 1].copy()
        elif args[i] == "--data-dir":
            data_dir = args[i + 1].copy()
        elif args[i] == "--out":
            out = args[i + 1].copy()
        else:
            raise Error("unknown flag " + args[i])
        i += 2
    if duckdb.byte_length() == 0 or data_dir.byte_length() == 0 or out.byte_length() == 0:
        raise Error("usage: bench_h2o_answers --duckdb FILE --data-dir DIR --out FILE")
    if Path(out).exists():
        raise Error(out + " exists; it is never overwritten")
    var session = open_pinned(String(realpath(duckdb)))
    var settings = session.start(1, _MEMORY_GIB * _GIB)
    var text = h2o_answers_text(session, String(realpath(data_dir)), settings.version)
    _ = session.close()
    Path(out).write_text(text)
    return String("recorded the answers of ") + String(len(suite(String("h2o")).queries)) + String(" h2o queries")
