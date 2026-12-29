"""The worker's protocol, driven as the runner drives it: a child process, a
line of JSON in, a line of JSON out.

    <prefix>/bin/python3.13 -I test_lane_protocol.py --site <dir> [--host-lib <lib>]...
        --corpus <dir> --lane-dir <dir> --libraries <pandas,polars,komira> --reference <dir>

Run by wheel_install_run.py (python/bench_lane/BUCK `protocol_test`) with
komira, pandas, polars and pyarrow installed. The cases:

- test_a_line_that_is_not_json_is_a_fault
- test_a_request_that_is_not_an_object_is_a_fault
- test_an_unknown_op_is_a_fault
- test_a_malformed_prepare_is_a_fault
- test_prepare_with_other_threads_than_started_is_a_fault
- test_run_before_prepare_is_a_fault
- test_a_run_with_no_key_is_a_fault
- test_a_bad_command_line_is_a_fault
- test_the_end_of_input_ends_the_worker_with_status_zero
- test_an_unknown_key_is_refused_no_query_and_the_worker_goes_on
- test_prepare_says_what_each_library_was_given
- test_a_timed_run_replies_the_row_count_only
- test_a_materialized_run_follows_its_reply_with_one_rows_line
- test_close_then_prepare_again_works
- test_a_library_that_raises_is_exec_fail_and_the_worker_goes_on
- test_komira_refusals_are_named_by_step_and_code
- test_komira_failures_while_running_are_exec_fail
- test_stdout_carries_replies_only
"""

import json
import os
import re
import sys


def _lane_dir(argv):
    return os.path.abspath(argv[argv.index("--lane-dir") + 1])


sys.path.insert(0, _lane_dir(sys.argv))

import lane_harness  # noqa: E402

CONTEXT = {}
LIBRARIES = []
FIRST = ""

TOKEN = re.compile(r"^[a-z0-9_.]+$")


def start(library, threads=2, args=None):
    return lane_harness.Worker(
        CONTEXT["lane-dir"],
        CONTEXT["host-lib"],
        *(["--library", library, "--threads", str(threads)] if args is None else args),
    )


def prepared(worker, dataset="h2o_groupby", threads=2, limit=None):
    tables = lane_harness.table_paths(CONTEXT["reference"], dataset)
    return worker.request(lane_harness.prepare_request(tables, threads, limit))


def expect_fault(worker, line):
    """Sends `line`; the reply is a fault, and the worker then exits 1."""
    worker.send_line(line)
    reply = json.loads(worker.read_line())
    assert reply["reply"] == "fault" and reply["message"], reply
    status, rest, stderr = worker.finish()
    assert status == 1 and rest == "", (status, rest, stderr[-300:])
    return reply["message"]


def test_a_line_that_is_not_json_is_a_fault():
    assert "not JSON" in expect_fault(start(FIRST), "{not json")
    assert "not JSON" in expect_fault(start(FIRST), "")


def test_a_request_that_is_not_an_object_is_a_fault():
    for line in ("[]", "42", '"prepare"', "null"):
        assert "not a JSON object" in expect_fault(start(FIRST), line), line


def test_an_unknown_op_is_a_fault():
    assert "unknown op" in expect_fault(start(FIRST), json.dumps({"op": "explode"}))
    assert "unknown op" in expect_fault(start(FIRST), json.dumps({"key": "x"}))


def test_a_malformed_prepare_is_a_fault():
    cases = [
        {"op": "prepare", "tables": []},
        {"op": "prepare", "threads": "2", "tables": []},
        {"op": "prepare", "threads": True, "tables": []},
        {"op": "prepare", "threads": 2},
        {"op": "prepare", "threads": 2, "tables": [{"name": "x"}]},
        {"op": "prepare", "threads": 2, "tables": {"x": "y"}},
        {"op": "prepare", "threads": 2, "tables": [], "memory_limit_bytes": "big"},
    ]
    for request in cases:
        expect_fault(start(FIRST), json.dumps(request))


def test_prepare_with_other_threads_than_started_is_a_fault():
    message = expect_fault(start(FIRST, threads=2), json.dumps({"op": "prepare", "threads": 3, "tables": []}))
    assert "3 threads" in message and "--threads 2" in message, message


def test_run_before_prepare_is_a_fault():
    request = lane_harness.run_request("h2o/q1", "select 1", False)
    assert "run before prepare" in expect_fault(start(FIRST), json.dumps(request))


def test_a_run_with_no_key_is_a_fault():
    worker = start(FIRST)
    assert prepared(worker)["reply"] == "prepared"
    expect_fault(worker, json.dumps({"op": "run", "sql": "select 1", "materialize": False}))


def test_a_bad_command_line_is_a_fault():
    for args in (
        [],
        ["--library", FIRST],
        ["--threads", "2"],
        ["--library", "duckdb", "--threads", "2"],
        ["--library", FIRST, "--threads", "0"],
        ["--library", FIRST, "--threads", "many"],
        ["--library", FIRST, "--threads"],
        ["--library", FIRST, "--threads", "2", "--extra", "x"],
    ):
        worker = start(None, args=args)
        reply = json.loads(worker.read_line())
        assert reply["reply"] == "fault" and reply["message"], (args, reply)
        status, _rest, _stderr = worker.finish()
        assert status == 1, args


def test_the_end_of_input_ends_the_worker_with_status_zero():
    for library in LIBRARIES:
        worker = start(library)
        assert prepared(worker)["reply"] == "prepared"
        status, rest, stderr = worker.finish()
        assert (status, rest) == (0, ""), (library, status, rest, stderr[-300:])


def test_an_unknown_key_is_refused_no_query_and_the_worker_goes_on():
    for library in [l for l in LIBRARIES if l != "komira"]:
        worker = start(library)
        assert prepared(worker)["reply"] == "prepared"
        for key in ("tpch/q99", "nope", "h2o/q11", "tpch/Q1", ""):
            reply, rows = worker.run(key, "select 1", materialize=True)
            assert reply == {"reply": "refused", "construct": "no_query"}, (library, key, reply)
            assert rows is None
        reply, _ = worker.run("h2o/q1", "select 1")
        assert reply["reply"] == "rows", reply
        assert worker.finish()[0] == 0


def test_prepare_says_what_each_library_was_given():
    for library in LIBRARIES:
        worker = start(library, threads=2)
        reply = prepared(worker, limit=2**30)
        assert reply["lane"] == "python" and reply["library"] == library, reply
        assert re.match(r"^\d+\.\d+", reply["version"]), reply
        if library == "pandas":
            assert reply["compare"] == "values", reply
            assert reply["threads"].startswith("1 (pandas runs on one thread"), reply
            assert reply["memory_limit"] == "none (pandas has no memory limit)", reply
        elif library == "polars":
            assert reply["compare"] == "values", reply
            assert reply["threads"].startswith("2 (") and "thread pool" in reply["threads"], reply
            assert reply["memory_limit"] == "none (polars has no memory limit)", reply
        else:
            assert reply["compare"] == "typed", reply
            assert reply["threads"] == "2" and reply["memory_limit"] == "1073741824 bytes", reply
        worker.finish()
    if "komira" in LIBRARIES:
        worker = start("komira", threads=1)
        assert prepared(worker, threads=1)["memory_limit"] == "none (the engine's own)"
        worker.finish()

def test_a_timed_run_replies_the_row_count_only():
    for library in LIBRARIES:
        worker = start(library)
        assert prepared(worker)["reply"] == "prepared"
        reply, rows = worker.run("h2o/q1", CONTEXT["queries"]["h2o/q1"], materialize=False)
        assert reply["reply"] == "rows" and reply["row_count"] == 8 and rows is None, (library, reply)
        # The types are the library's own, the same as those of a materialized
        # run (pandas keeps a sum of int32 an INTEGER, polars makes it BIGINT).
        full, full_rows = worker.run("h2o/q1", CONTEXT["queries"]["h2o/q1"], materialize=True)
        assert len(full_rows) == 8 and reply["types"] == full["types"], (library, reply, full)
        assert len(reply["types"]) == 2 and reply["types"][0] == "VARCHAR", (library, reply)
        # Nothing else was written: the next line is the reply to the next request.
        assert worker.request({"op": "close"}) == {"reply": "closed"}
        assert worker.finish()[:2] == (0, "")


def test_a_materialized_run_follows_its_reply_with_one_rows_line():
    for library in LIBRARIES:
        worker = start(library)
        assert prepared(worker)["reply"] == "prepared"
        reply, rows = worker.run("h2o/q1", CONTEXT["queries"]["h2o/q1"], materialize=True)
        assert reply["reply"] == "rows" and reply["row_count"] == 8 == len(rows), (library, reply)
        assert all(list(r.keys()) == ["id1", "v1"] for r in rows), library
        assert sorted(r["id1"] for r in rows) == ["id00{}".format(n) for n in range(1, 9)], library
        assert isinstance(rows[0]["v1"], (int, str)), rows[0]
        assert worker.request({"op": "close"}) == {"reply": "closed"}
        assert worker.finish()[:2] == (0, "")


def test_close_then_prepare_again_works():
    for library in LIBRARIES:
        worker = start(library)
        first = prepared(worker, dataset="h2o_groupby")
        reply, _ = worker.run("h2o/q1", CONTEXT["queries"]["h2o/q1"])
        assert reply["reply"] == "rows", reply
        assert worker.request({"op": "close"}) == {"reply": "closed"}
        assert worker.request({"op": "close"}) == {"reply": "closed"}, "closing twice is not a fault"
        second = prepared(worker, dataset="h2o_join")
        assert second == first, (first, second)
        # komira refuses j1's `x.*` beside other items (a refusal of the
        # engine, not of the lane); its SQL is the same join without it.
        sql = CONTEXT["queries"]["h2o/j1"]
        if library == "komira":
            sql = "select x.id1, v2 from x inner join small using (id1)"
        reply, _ = worker.run("h2o/j1", sql)
        assert reply["reply"] == "rows" and reply["row_count"] == 240, (library, reply)
        assert worker.request({"op": "close"}) == {"reply": "closed"}
        # A run after a close, before the next prepare, is a fault.
        expect_fault(worker, json.dumps(lane_harness.run_request("h2o/j1", "select 1", False)))


def test_a_library_that_raises_is_exec_fail_and_the_worker_goes_on():
    if "komira" in LIBRARIES:
        return
    worker = start(FIRST)
    # Only `region` is named, so the group-by query finds no table `x`.
    reply = worker.request(lane_harness.prepare_request({"region": "/nonexistent/region.parquet"}, 2))
    assert reply["reply"] == "prepared", reply
    reply, rows = worker.run("h2o/q1", "select 1", materialize=True)
    assert reply["reply"] == "exec_fail" and reply["message"], reply
    assert rows is None
    reply, _ = worker.run("tpch/q99", "select 1")
    assert reply == {"reply": "refused", "construct": "no_query"}, reply
    assert worker.finish()[0] == 0


def test_komira_refusals_are_named_by_step_and_code():
    if "komira" not in LIBRARIES:
        return
    worker = start("komira")
    assert prepared(worker, dataset="tpch")["reply"] == "prepared"
    reply, _ = worker.run("tpch/q1", "selec nonsense")
    assert reply["reply"] == "refused" and TOKEN.match(reply["construct"]), reply
    assert reply["construct"].startswith("parse"), reply
    reply, _ = worker.run("tpch/q1", "select no_such_column from region")
    assert reply["reply"] == "refused" and TOKEN.match(reply["construct"]), reply
    assert reply["construct"].startswith("bind"), reply
    reply, _ = worker.run("tpch/q1", "select r_name from region")
    assert reply["reply"] == "rows" and reply["row_count"] == 5, reply
    assert worker.finish()[0] == 0


def test_komira_failures_while_running_are_exec_fail():
    if "komira" not in LIBRARIES:
        return
    import komira

    from lane_libraries import komira_outcome

    refusal = komira.KomiraError("lower: window", status=-3, code="LOWERING_WINDOW_UNSERVED", step="lower")
    assert komira_outcome(refusal) == ("refused", "lower.lowering_window_unserved")
    no_code = komira.KomiraError("bind: x", status=-3, step="bind")
    assert komira_outcome(no_code) == ("refused", "bind")
    no_step = komira.KomiraError("x", status=-3, code="SQL_NOT_SUPPORTED")
    assert komira_outcome(no_step) == ("refused", "sql_not_supported")
    odd = komira.KomiraError("x", status=-3, code="A-B C", step="parse")
    assert komira_outcome(odd) == ("refused", "parse.a_b_c")
    memory = komira.MemoryLimitError("execute: out of budget", status=-3, code="MEMORY_BUDGET_EXCEEDED", step="execute")
    assert komira_outcome(memory) == ("exec_fail", "execute: out of budget")
    at_execute = komira.KomiraError("execute: read failed", status=-3, code="STORAGE_IO", step="execute")
    assert komira_outcome(at_execute) == ("exec_fail", "execute: read failed")
    nothing = komira.KomiraError("the stream broke")
    assert komira_outcome(nothing) == ("exec_fail", "the stream broke")


def test_stdout_carries_replies_only():
    for library in LIBRARIES:
        worker = start(library)
        assert prepared(worker)["reply"] == "prepared"
        reply, _ = worker.run("h2o/q5", CONTEXT["queries"]["h2o/q5"])
        assert reply["reply"] == "rows", reply
        status, rest, _stderr = worker.finish()
        assert (status, rest) == (0, ""), (library, status, rest)


def main(argv):
    opts = lane_harness.parse_args(argv, valued=("--corpus", "--lane-dir", "--libraries", "--reference"))
    CONTEXT.update(opts)
    LIBRARIES.extend(opts["libraries"].split(","))
    global FIRST
    FIRST = LIBRARIES[0]
    with open(os.path.join(opts["corpus"], "tpch.mojo"), encoding="utf-8") as f:
        tpch = f.read()
    with open(os.path.join(opts["corpus"], "h2o.mojo"), encoding="utf-8") as f:
        h2o = f.read()
    import corpus_keys

    CONTEXT["queries"] = corpus_keys.corpus_queries(tpch, h2o)
    names = sorted(n for n in globals() if n.startswith("test_"))
    for name in names:
        globals()[name]()
        print("ok", name)
    print("{} cases pass".format(len(names)))


if __name__ == "__main__":
    main(sys.argv[1:])
