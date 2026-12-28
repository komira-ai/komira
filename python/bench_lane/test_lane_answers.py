"""Every corpus key through one library's worker, held to DuckDB's answer.

    <prefix>/bin/python3.13 -I test_lane_answers.py --site <dir> [--host-lib <lib>]...
        --corpus <dir> --lane-dir <dir> --reference <dir> --library <pandas|polars|komira>

Run by wheel_install_run.py in the lane's environment (python/bench_lane/BUCK).
The worker is started as the runner starts it and driven through the protocol:
`prepare` over the tiny reference's Parquet files of one dataset, a `run` with
`materialize` for each key of that dataset, `close`, and the next dataset. Each
answer is compared with the reference's `answers.json` entry by the runner's
rules (lane_compare.py): the rows as a multiset, in the ORDER BY's order when
the query has one, ints and text exact, floats within the tolerance, decimals
as floats for `compare: values`, and for `compare: typed` the declared types
too.

pandas and polars answer every key. komira may refuse a query (the engine's
refusal, `refused` with its token) or fail while running it (`exec_fail`, an
execution error of the engine): the runner records those as UNSUPPORTED and
EXEC_FAIL, the results of the benchmark, so here they are printed and do not
fail the test, which holds the lane, not the engine's coverage. A wrong
answer, a `refused` or `exec_fail` from pandas or polars, or a fault fails it,
and the failures are listed by key.

Derived from TPC-H; not comparable to published TPC-H results.
"""

import json
import os
import re
import sys


def _lane_dir(argv):
    return os.path.abspath(argv[argv.index("--lane-dir") + 1])


sys.path.insert(0, _lane_dir(sys.argv))

import corpus_keys  # noqa: E402
import lane_compare  # noqa: E402
import lane_harness  # noqa: E402

THREADS = 2
MEMORY_LIMIT_BYTES = 2**30
DATASETS = ("tpch", "h2o_groupby", "h2o_join")


def verdict_of(answer, reply, rows, mode, library="komira"):
    """(verdict, detail) of one `run` reply: `ok`, `refused` (a refusal),
    `exec_fail` (komira's execution error) or `FAIL`."""
    if reply["reply"] == "refused":
        return "refused", reply["construct"]
    if reply["reply"] == "exec_fail" and library == "komira":
        return "exec_fail", reply["message"][:300]
    if reply["reply"] != "rows":
        return "FAIL", json.dumps(reply)[:300]
    if rows is None:
        return "FAIL", "no rows line followed the rows reply"
    columns = list(rows[0].keys()) if rows else answer["columns"]
    if any(list(r.keys()) != columns for r in rows):
        return "FAIL", "the rows do not all have the same keys"
    if reply["row_count"] != len(rows):
        return "FAIL", "row_count {} for {} rows".format(reply["row_count"], len(rows))
    cells = [list(r.values()) for r in rows]
    found = lane_compare.compare_answer(answer, columns, reply["types"], cells, mode)
    return ("FAIL", found[0][:300]) if found else ("ok", "")


def main(argv):
    opts = lane_harness.parse_args(argv, valued=("--corpus", "--lane-dir", "--reference", "--library"))
    library = opts["library"]
    with open(os.path.join(opts["reference"], "answers.json"), encoding="utf-8") as f:
        answers = json.load(f)
    assert sorted(answers) == sorted(corpus_keys.KEYS), "answers.json holds {}, not the corpus keys".format(sorted(answers))

    queries = corpus_queries(opts["corpus"])
    worker = lane_harness.Worker(opts["lane-dir"], opts["host-lib"], "--library", library, "--threads", str(THREADS))
    results = []
    for dataset in DATASETS:
        tables = lane_harness.table_paths(opts["reference"], dataset)
        prepared = worker.request(lane_harness.prepare_request(tables, THREADS, MEMORY_LIMIT_BYTES))
        assert prepared["reply"] == "prepared", prepared
        assert prepared["lane"] == "python" and prepared["library"] == library, prepared
        assert prepared["compare"] == ("typed" if library == "komira" else "values"), prepared
        mode = prepared["compare"]
        for key in corpus_keys.KEYS:
            if lane_harness.dataset_of(key) != dataset:
                continue
            reply, rows = worker.run(key, queries[key], materialize=True)
            results.append((key,) + verdict_of(answers[key], reply, rows, mode, library))
        assert worker.request({"op": "close"}) == {"reply": "closed"}
    status, rest, stderr = worker.finish()
    assert status == 0 and rest == "", "the worker ended with status {} and wrote {!r} after the last close; stderr: {}".format(
        status, rest, stderr[-500:]
    )

    print("{} (version {}): {} answers against DuckDB's, over the tiny reference (derived from TPC-H; not comparable to published TPC-H results)".format(
        library, prepared["version"], len(results)))
    print("key         result    detail")
    for key, verdict, detail in results:
        print("{:<11} {:<9} {}".format(key, verdict, detail))
    passed = sum(1 for r in results if r[1] == "ok")
    refused = sum(1 for r in results if r[1] == "refused")
    failed_running = sum(1 for r in results if r[1] == "exec_fail")
    print("{} of {} answered and equal, {} refused, {} failed while running, {} wrong or broken".format(
        passed, len(results), refused, failed_running, len(results) - passed - refused - failed_running))
    failing = ["{}: {}".format(k, d) for k, v, d in results if v == "FAIL"]
    assert not failing, "{} keys fail: {}".format(len(failing), "; ".join(failing))
    if library != "komira":
        assert refused == 0, "pandas and polars answer every key"


def corpus_queries(directory):
    """{key: SQL} of the corpus files in `directory` (tpch.mojo, h2o.mojo)."""
    with open(os.path.join(directory, "tpch.mojo"), encoding="utf-8") as f:
        tpch = f.read()
    with open(os.path.join(directory, "h2o.mojo"), encoding="utf-8") as f:
        h2o = f.read()
    return corpus_keys.corpus_queries(tpch, h2o)


if __name__ == "__main__":
    main(sys.argv[1:])
