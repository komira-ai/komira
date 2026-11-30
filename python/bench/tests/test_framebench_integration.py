"""The benchmark harness run as the farm runs it, at a small row count
(python/bench/BUCK, `framebench_integration`): bench_main.py and its child
processes in the benchmark's own environment, reading this machine's /proc.

    <prefix>/bin/python3.13 -I test_framebench_integration.py --site <dir>
        [--host-lib <lib>]... --tasks <id,...> --lib <dir> --main <bench_main.py>

In order:

- `part` of every task of `--tasks` at `ROWS` rows through bench_main.py
  (each library in a child process of its own): every library answers, the
  three answers agree, and they equal the answer pyarrow computes on its own
  from the data files the part wrote (`oracle`), which is how a defect all
  three libraries' code shared would show;
- a part of one library (`--libraries`) runs only that library;
- a part whose `--after` is not a part is refused, naming it;
- `child` of an unknown task writes the error to its report and exits 1;
- `spawn` of a child that raises names its last line; of one that ends on
  SIGKILL gives the signal; of one that never ends, with a limit of 0 s,
  kills it (`timed_out`): the child waits on `signal.pause()`, which only a
  signal ends, so no timing decides the outcome.

Every `test_*` function runs; a failing one is named, and the first failure
is raised.
"""

import ctypes
import json
import os
import subprocess
import sys
import tempfile
import traceback

OPTS = {}
ROWS = 3000


def parse(argv):
    opts = {"host_lib": []}
    i = 0
    while i < len(argv):
        flag = argv[i]
        if i + 1 >= len(argv):
            raise SystemExit("test_framebench_integration: {} needs a value".format(flag))
        if flag == "--host-lib":
            opts["host_lib"].append(argv[i + 1])
        else:
            opts[flag[2:]] = argv[i + 1]
        i += 2
    for k in ("lib", "main", "tasks"):
        if k not in opts:
            raise SystemExit("test_framebench_integration: --{} is required".format(k))
    return opts


def main_argv():
    argv = [sys.executable, "-I", OPTS["main"], "--lib", OPTS["lib"]]
    for lib in OPTS["host_lib"]:
        argv += ["--host-lib", lib]
    return argv


def oracle(task, d):
    """`task`'s answer computed by pyarrow alone from the data in `d`."""
    import numpy as np
    import pyarrow as pa
    import pyarrow.compute as pc
    import pyarrow.csv as pacsv
    import pyarrow.parquet as pq

    if task.id == "read_csv":
        return pacsv.read_csv(os.path.join(d, "lineitem.csv"))
    li = pq.read_table(os.path.join(d, "lineitem.parquet"))
    if task.id == "read_parquet":
        return li
    if task.id == "sort":
        return li.sort_by([("l_extendedprice", "descending"), ("l_orderkey", "ascending"), ("l_linenumber", "ascending")])
    if task.id == "groupby_sum":
        sums = li.group_by("l_suppkey").aggregate([("l_extendedprice", "sum")])
        return pa.table({"l_suppkey": sums.column("l_suppkey"), "total": sums.column("l_extendedprice_sum")})
    if task.id == "filter_project":
        keep = pc.and_(pc.equal(li.column("l_shipmode"), "AIR"), pc.less(li.column("l_quantity"), 24))
        return li.filter(keep).select(["l_orderkey", "l_linenumber", "l_extendedprice", "l_shipdate"])
    if task.id == "join":
        o = pq.read_table(os.path.join(d, "orders.parquet")).select(["o_orderkey", "o_custkey", "o_orderdate"])
        j = li.select(["l_orderkey", "l_linenumber", "l_extendedprice"]).join(o, keys="l_orderkey", right_keys="o_orderkey", join_type="inner")
        return j.select(["l_orderkey", "l_linenumber", "l_extendedprice", "o_custkey", "o_orderdate"])
    if task.id == "topn_per_group":
        s = li.sort_by([("l_suppkey", "ascending"), ("l_extendedprice", "descending"), ("l_orderkey", "ascending"), ("l_linenumber", "ascending")])
        supp = s.column("l_suppkey").to_numpy()
        first = np.searchsorted(supp, supp, side="left")
        rank = np.arange(len(supp)) - first
        return s.filter(pa.array(rank < 3)).select(["l_suppkey", "l_orderkey", "l_linenumber", "l_extendedprice"])
    raise AssertionError("no oracle for {}".format(task.id))


def run_part_cli(task_id, workdir, after=None, extra=()):
    out = os.path.join(workdir, "part.json")
    run_id = os.path.join(workdir, "run_id")
    with open(run_id, "w", encoding="utf-8") as f:
        f.write("test-run\nignored\n")
    argv = main_argv() + ["part", "--task", task_id, "--rows", str(ROWS), "--seed", "7", "--runs", "2", "--timeout-s", "600", "--run-id", run_id, "--out-json", out]
    if after:
        argv += ["--after", after]
    argv += list(extra)
    p = subprocess.run(argv, cwd=workdir, stdin=subprocess.DEVNULL, capture_output=True, check=False)
    return p, out


def test_every_task_through_bench_main_agrees_with_pyarrow():
    from framebench import answer, tasks

    failures = []
    for task_id in OPTS["tasks"].split(","):
        task = tasks.task(task_id)
        d = tempfile.mkdtemp(dir=os.getcwd())
        work = os.path.join(d, "work")
        os.mkdir(work)
        p, out = run_part_cli(task_id, work)
        assert p.returncode == 0, "{}: {}".format(task_id, p.stderr.decode()[-2000:])
        with open(out, encoding="utf-8") as f:
            part = json.load(f)
        assert part["run_id"] == "test-run" and part["rows"] == ROWS and part["runs"] == 2
        assert sorted(part["files"]) == sorted(task.files())
        for e in part["entries"]:
            if e["status"] != "ok":
                failures.append("{} {}: {} {}".format(task_id, e["library"], e["status"], e["error"]))
                continue
            assert len(e["warm_ns"]) == 2 and e["cold_ns"] > 0 and e["peak_rss_bytes"] > 0
            assert e["peak_scope"] in ("task", "process") and e["threads"]["threads"] >= 1
            assert e["loadavg_before"] is not None
        if any(e["status"] != "ok" for e in part["entries"]):
            continue
        want = answer.canonical(oracle(task, work), task)
        digest = answer.digest(want, task)
        got = {e["library"]: e["answer"] for e in part["entries"]}
        for lib, a in got.items():
            if a != {"rows": want.num_rows, "sha256": digest}:
                failures.append("{} {}: answered {} rows ({}), pyarrow {} rows ({})".format(task_id, lib, a["rows"], a["sha256"][:12], want.num_rows, digest[:12]))
        assert want.num_rows > 0, task_id
        assert part["answers_equal"] or failures, task_id
    assert not failures, "; ".join(failures)


def test_a_part_of_one_library_runs_only_it():
    d = tempfile.mkdtemp(dir=os.getcwd())
    p, out = run_part_cli("groupby_sum", d, extra=["--libraries", "polars"])
    assert p.returncode == 0, p.stderr.decode()[-2000:]
    with open(out, encoding="utf-8") as f:
        part = json.load(f)
    assert part["libraries"] == ["polars"] and [e["library"] for e in part["entries"]] == ["polars"]
    assert part["entries"][0]["status"] == "ok" and part["answers_equal"] is False


def test_a_part_after_something_that_is_not_a_part_is_refused():
    d = tempfile.mkdtemp(dir=os.getcwd())
    after = os.path.join(d, "after.json")
    with open(after, "w", encoding="utf-8") as f:
        json.dump({"other": 1}, f)
    p, _ = run_part_cli("sort", d, after=after)
    assert p.returncode == 2, p.returncode
    assert p.stderr.decode() == "bench_main: --after {} is not a part\n".format(after), p.stderr.decode()


def test_a_child_of_an_unknown_task_reports_the_error():
    d = tempfile.mkdtemp(dir=os.getcwd())
    report = os.path.join(d, "r.json")
    argv = main_argv() + ["child", "--library", "pandas", "--task", "pivot", "--data-dir", d, "--runs", "1", "--threads", "1", "--report", report]
    p = subprocess.run(argv, cwd=d, stdin=subprocess.DEVNULL, capture_output=True, check=False)
    assert p.returncode == 1, p.returncode
    with open(report, encoding="utf-8") as f:
        assert json.load(f) == {"error": "ValueError: no task pivot; the tasks are groupby_sum, filter_project, join, read_csv, read_parquet, sort, topn_per_group"}


def test_spawn_reports_how_a_child_ended():
    import signal

    from framebench import run

    raised = run.spawn([sys.executable, "-I", "-c", "raise KeyError('k')"], 600)
    assert raised == run.Outcome(1, False, "KeyError: 'k'"), raised
    killed = run.spawn([sys.executable, "-I", "-c", "import os, signal; os.kill(os.getpid(), signal.SIGKILL)"], 600)
    assert killed == run.Outcome(-signal.SIGKILL, False, ""), killed
    waited = run.spawn([sys.executable, "-I", "-c", "import signal; signal.pause()"], 0)
    assert waited.timed_out and waited.returncode == -signal.SIGKILL, waited


def main(argv):
    OPTS.update(parse(argv))
    for lib in OPTS["host_lib"]:
        ctypes.CDLL(lib, mode=ctypes.RTLD_GLOBAL)
    OPTS["lib"] = os.path.abspath(OPTS["lib"])
    OPTS["main"] = os.path.abspath(OPTS["main"])
    sys.path.insert(0, OPTS["lib"])
    names = sorted(n for n in globals() if n.startswith("test_"))
    failures = []
    for n in names:
        try:
            globals()[n]()
        except Exception as e:
            sys.stderr.write("--- {} failed ---\n{}".format(n, "".join(traceback.format_exception(e))))
            failures.append("{}: {}: {}".format(n, type(e).__name__, e))
    if failures:
        for f in failures[1:]:
            sys.stderr.write("also failed: {}\n".format(f))
        raise AssertionError(failures[0])


if __name__ == "__main__":
    main(sys.argv[1:])
