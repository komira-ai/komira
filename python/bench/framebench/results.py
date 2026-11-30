"""The results file: every part of a run merged into one document, the one
the site reads (python/bench/results.json; python/bench/README.md says what
each field means).

`merge(parts, sizes, harness_sha256)` builds it from the parts of one run
(run.py), each of which ran one or more of the libraries, and refuses, with
`ValueError` naming the problem, parts whose entries are not exactly one per
task of `tasks.TASKS`, row count of `sizes` and library, that disagree on
the run id, seed, warm runs or time limit, whose libraries report different
versions, or that, for one task and size, wrote different data (a file's
SHA-256 or size differs). It compares the answers of the libraries of a task
and size across their parts (`run.agreement`). `validate(doc, sizes, harness_sha256)` holds a
results document to the same shape, and to the harness that made it: the
document's `harness_sha256` must be `harness_sha256`, the digest of the
harness's sources now (`harness_digest`), so a change to what is measured
needs a new run.

`MIN_RUNS` is the fewest warm runs a published document may have.
"""

import hashlib
import os
import statistics

from . import machine as machine_mod
from . import run as run_mod
from . import tasks as tasks_mod

FORMAT = 1
MIN_RUNS = 5
STATUSES = ("failed", "killed", "ok", "timed_out")

METHOD = {
    "cold": (
        "the first run of the task in a new process, after the process imported the library and read "
        "the inputs; the files were just written, so they are in the operating system's page cache"
    ),
    "data": (
        "a lineitem-shaped table and its orders table drawn from the seed with numpy's PCG64 "
        "(python/bench/framebench/data.py); not TPC-H data, and not comparable to published TPC-H results"
    ),
    "dtypes": (
        "each library reads the inputs with its own defaults; input_dtypes names the types it gave them "
        "(pandas reads a Parquet date column as Python date objects)"
    ),
    "memory": (
        "peak resident set of the library's process during the cold run (Linux VmHWM, reset when the run "
        "starts), the inputs it holds included; peak_rss_warm_bytes is the same over the warm runs"
    ),
    "limit": (
        "a part, writing the data and running one library, may take timeout_s seconds; a library still "
        "running then is killed and its status is timed_out"
    ),
    "order": (
        "each library runs a task at a size in a build action of its own (a part), which writes the data "
        "from the seed and runs the library in a process of its own; the parts run one at a time, in the "
        "order of `libraries` within a task and size, and the merge refuses the parts of a task and size "
        "whose data files differ (SHA-256 and size)"
    ),
    "statistic": "median of the warm runs, which follow the cold run in the same process; the answer of the last warm run is checked after every timed run",
    "threads": (
        "komira: Session(threads=) set to the CPUs the process may use; polars: its own pool, sized from "
        "the same CPUs; pandas: one thread, pyarrow's pool for read_parquet (io_threads)"
    ),
    "timer": "time.perf_counter_ns around the call, up to the materialized answer",
}


def harness_digest(lib_dir, main):
    """The SHA-256 of the harness: every `.py` file below `lib_dir` (by its
    path below it, in sorted order) and the entry script `main`."""
    h = hashlib.sha256()
    files = []
    for top, dirs, names in os.walk(lib_dir):
        dirs.sort()
        files += [os.path.join(top, n) for n in names if n.endswith(".py")]
    for path in sorted(files, key=lambda p: os.path.relpath(p, lib_dir)):
        with open(path, "rb") as f:
            h.update(os.path.relpath(path, lib_dir).encode() + b"\0" + f.read() + b"\0")
    with open(main, "rb") as f:
        h.update(b"main\0" + f.read())
    return h.hexdigest()


def _seconds(ns):
    return round(ns / 1e9, 6)


def _entry(part, e, machine_index):
    out = {
        "library": e["library"],
        "loadavg_after": e.get("loadavg_after"),
        "loadavg_before": e.get("loadavg_before"),
        "machine": machine_index,
        "rows": part["rows"],
        "status": e["status"],
        "task": part["task"],
    }
    if e["status"] != "ok":
        out["error"] = e["error"]
        return out
    runs = [_seconds(ns) for ns in e["warm_ns"]]
    out.update({
        "answer_agrees": e["answer_agrees"],
        "answer_error": e["answer_error"],
        "answer_rows": e["answer"]["rows"] if e["answer"] else None,
        "answer_sha256": e["answer"]["sha256"] if e["answer"] else None,
        "cold_s": _seconds(e["cold_ns"]),
        "input_dtypes": e["input_dtypes"],
        "load_s": _seconds(e["load_ns"]),
        "max_s": max(runs),
        "median_s": round(statistics.median(runs), 6),
        "min_s": min(runs),
        "peak_rss_bytes": e["peak_rss_bytes"],
        "peak_rss_warm_bytes": e["peak_rss_warm_bytes"],
        "peak_scope": e["peak_scope"],
        "rss_after_load_bytes": e["rss_after_load_bytes"],
        "runs_s": runs,
        "threads": e["threads"],
    })
    return out


def _same(parts, field):
    values = {repr(p[field]) for p in parts}
    if len(values) != 1:
        raise ValueError("the parts disagree on {}: {}".format(field, ", ".join(sorted(values))))
    return parts[0][field]


def _data(task, rows, group):
    """{file: {bytes, sha256, seconds: {library: s}}} of the parts `group`
    of `task` at `rows` rows, which must have written the same files."""
    files, seen = {}, None
    for p in group:
        if not p["files"]:
            continue
        mine = {n: (f["bytes"], f["sha256"]) for n, f in p["files"].items()}
        if seen is not None and mine != seen:
            raise ValueError("the parts of {} at {} rows wrote different data: {} and {}".format(task, rows, sorted(seen.items()), sorted(mine.items())))
        seen = mine
        for n, f in p["files"].items():
            out = files.setdefault(n, {"bytes": f["bytes"], "seconds": {}, "sha256": f["sha256"]})
            for e in p["entries"]:
                out["seconds"][e["library"]] = f["seconds"]
    return files


def merge(parts, sizes, harness_sha256):
    """The results document of `parts` (the module's doc)."""
    want = [(t.id, n, lib) for n in sizes for t in tasks_mod.TASKS for lib in tasks_mod.LIBRARIES]
    got = sorted((p["task"], p["rows"], e["library"]) for p in parts for e in p["entries"])
    if got != sorted(want):
        missing = sorted(set(want) - set(got))
        extra = sorted(set(got) - set(want))
        dup = sorted({k for k in got if got.count(k) > 1})
        raise ValueError("the parts are not one per task, size and library: missing {}, not of the run {}, twice {}".format(missing, extra, dup))
    for field in ("format", "run_id", "runs", "seed", "timeout_s", "versions"):
        _same(parts, field)
    if parts[0]["format"] != FORMAT:
        raise ValueError("the parts are of format {}, this merges format {}".format(parts[0]["format"], FORMAT))
    versions = dict(parts[0]["versions"])
    for p in parts:
        for e in p["entries"]:
            if e["status"] == "ok":
                seen = versions.setdefault(e["library"], e["version"])
                if seen != e["version"]:
                    raise ValueError("{} reports versions {} and {}".format(e["library"], seen, e["version"]))
    machines, results, part_rows = [], [], []
    for n in sizes:
        for t in tasks_mod.TASKS:
            group = [p for p in parts if (p["task"], p["rows"]) == (t.id, n)]
            files = _data(t.id, n, group)
            by_lib, where = {}, {}
            for p in group:
                m = machine_mod.stable(p["machine"])
                if m not in machines:
                    machines.append(m)
                for e in p["entries"]:
                    by_lib[e["library"]] = dict(e)
                    where[e["library"]] = (machines.index(m), p["machine"])
            entries = [by_lib[lib] for lib in tasks_mod.LIBRARIES]
            equal = run_mod.agreement(entries)
            results += [_entry(group[0], e, where[e["library"]][0]) for e in entries]
            indexes = {lib: where[lib][0] for lib in tasks_mod.LIBRARIES}
            part_rows.append({
                "answers_equal": equal,
                "files": files,
                "machines": indexes,
                "probes": {lib: where[lib][1] for lib in tasks_mod.LIBRARIES},
                "rows": n,
                "same_machine": len(set(indexes.values())) == 1,
                "task": t.id,
            })
    return {
        "format": FORMAT,
        "harness_sha256": harness_sha256,
        "libraries": list(tasks_mod.LIBRARIES),
        "machines": machines,
        "method": dict(METHOD, runs=parts[0]["runs"], timeout_s=parts[0]["timeout_s"], warmup_runs=1),
        "parts": part_rows,
        "results": results,
        "run_id": parts[0]["run_id"],
        "seed": parts[0]["seed"],
        "sizes": list(sizes),
        "tasks": [
            {
                "answer": [list(c) for c in t.answer],
                "catalogue": t.catalogue,
                "id": t.id,
                "ordered": t.ordered,
                "question": t.question,
            }
            for t in tasks_mod.TASKS
        ],
        "versions": versions,
    }


def _need(cond, what):
    if not cond:
        raise ValueError("results: " + what)


def validate(doc, sizes, harness_sha256):
    """Raises `ValueError` naming the first way `doc` is not a results
    document of this harness for `sizes` (the module's doc)."""
    _need(doc.get("format") == FORMAT, "format is {}, not {}".format(doc.get("format"), FORMAT))
    _need(doc.get("harness_sha256") == harness_sha256, "made by harness {}, the harness now is {}: run the benchmark again (python/bench/README.md)".format(doc.get("harness_sha256"), harness_sha256))
    _need(doc.get("sizes") == list(sizes), "sizes are {}, not {}".format(doc.get("sizes"), list(sizes)))
    _need(doc.get("libraries") == list(tasks_mod.LIBRARIES), "libraries are {}".format(doc.get("libraries")))
    _need([t.get("id") for t in doc.get("tasks", [])] == [t.id for t in tasks_mod.TASKS], "tasks are {}".format([t.get("id") for t in doc.get("tasks", [])]))
    runs = doc.get("method", {}).get("runs")
    _need(isinstance(runs, int) and runs >= MIN_RUNS, "warm runs are {}, at least {} are published".format(runs, MIN_RUNS))
    for lib in tasks_mod.LIBRARIES:
        _need(isinstance(doc.get("versions", {}).get(lib), str), "no version of {}".format(lib))
    want = [(t.id, n, lib) for n in sizes for t in tasks_mod.TASKS for lib in tasks_mod.LIBRARIES]
    got = [(r.get("task"), r.get("rows"), r.get("library")) for r in doc.get("results", [])]
    _need(got == want, "the results are not one per task, size and library in order")
    n_machines = len(doc.get("machines", []))
    for r in doc["results"]:
        where = "{} {} at {} rows".format(r["library"], r["task"], r["rows"])
        _need(r.get("status") in STATUSES, "{}: status {}".format(where, r.get("status")))
        _need(isinstance(r.get("machine"), int) and 0 <= r["machine"] < n_machines, "{}: machine {}".format(where, r.get("machine")))
        if r["status"] != "ok":
            _need(isinstance(r.get("error"), str) and r["error"], "{}: {} with no error".format(where, r["status"]))
            continue
        _need(len(r.get("runs_s", [])) == runs, "{}: {} runs, not {}".format(where, len(r.get("runs_s", [])), runs))
        _need(r.get("median_s") == round(statistics.median(r["runs_s"]), 6), "{}: median_s is not the median of runs_s".format(where))
        for k in ("cold_s", "peak_rss_bytes"):
            _need(isinstance(r.get(k), (int, float)) and r[k] >= 0, "{}: {} is {}".format(where, k, r.get(k)))
        _need((r.get("answer_sha256") is None) == isinstance(r.get("answer_error"), str), "{}: neither an answer nor why not".format(where))
    _need(len(doc.get("parts", [])) == len(sizes) * len(tasks_mod.TASKS), "parts are not one per task and size")
