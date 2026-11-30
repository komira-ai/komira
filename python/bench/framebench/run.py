"""One part of the benchmark: one task at one row count, one library (or
several, one after another), on one machine and one copy of the data (the
action of one `<task>_<size>_<library>` target of python/bench/run/BUCK,
`framebench` in python/bench/defs.bzl).

`run_part(task, rows, opts, child, probe)`:

1. probes the machine (machine.py);
2. writes the task's data files into `opts.workdir` (data.py), each by a
   child process, so this process never holds the data, records each
   file's SHA-256 and size, and flushes them to disk (`os.sync`) so no
   library's runs share the disk with their write-back; when a file cannot
   be written, every library's entry is "failed" with `error` "the data was
   not written: ..." and no library runs;
3. runs each library of `opts.libraries`, in that order, in a child process
   of its own (measure.py), one at a time, with the load average before and
   after it;
4. compares the answers' digests and returns the part: its `entries`, one
   per library, each with a `status`:
   - "ok": the report of measure.py, and `answer_agrees`: True when another
     library that answered gave the same digest, False when none did, None
     when no other library answered or this one's answer was not the task's
     (`answer` None, `answer_error` says why);
   - "failed": the child raised; `error` is its last stderr line (the
     exception's `Type: message`);
   - "killed": the child ended on a signal (`error` names it; SIGKILL is
     also what the kernel's out-of-memory killer sends);
   - "timed_out": the part's limit ran out (below).

`opts.timeout_s` is the limit of the whole part, from its start: every child
(each data file's and each library's) is given what is left of it and killed
when that runs out, so a part ends within its limit whatever its libraries
do. A library still running then, or not started because nothing was left,
is "timed_out"; a data file not written by then fails the part's data.

A library that fails is a result like any other: the part records it and the
run goes on. `answers_equal` is True when at least two libraries answered
and every answer's digest is the same (results.py compares the libraries of
the parts of one task and size, which run in parts of their own).

`child(argv, timeout_s)` runs a child and returns an `Outcome`, `probe()` is
the machine probe, `load()` the load average now, `sync()` the flush to
disk and `clock()` seconds on a monotonic clock: arguments, so the tests can
stand in for them.
"""

import json
import os
import platform
import signal
import subprocess
import time
from dataclasses import dataclass

import numpy
import pyarrow

from . import data as data_mod
from . import machine as machine_mod
from . import tasks as tasks_mod

FORMAT = 1


@dataclass
class Outcome:
    """How a child ended: its exit status (negative: the signal that ended
    it), whether it was killed at the time limit, and the last line it wrote
    to stderr."""

    returncode: int
    timed_out: bool
    last_line: str


@dataclass
class Options:
    """What a part is run with: the seed, the warm runs per library, the
    time limit of the whole part, the working directory, the threads to give
    komira, the run id, the argv that starts a child of the harness
    (`child_argv + [command, ...]`) and the libraries it runs, in order."""

    seed: int
    runs: int
    timeout_s: int
    workdir: str
    threads: int
    run_id: str
    child_argv: list
    libraries: tuple = tasks_mod.LIBRARIES


def _last_line(text):
    lines = [l for l in text.splitlines() if l.strip()]
    return lines[-1] if lines else ""


def spawn(argv, timeout_s):
    """Runs `argv` with this process's environment and waits at most
    `timeout_s` seconds for it."""
    try:
        p = subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=timeout_s, check=False)
    except subprocess.TimeoutExpired as e:
        return Outcome(-signal.SIGKILL, True, _last_line((e.stderr or b"").decode("utf-8", "replace")))
    return Outcome(p.returncode, False, _last_line(p.stderr.decode("utf-8", "replace")))


def _read_report(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def _ended(outcome, report, timeout_s):
    """The entry fields of a child that did not end well."""
    if outcome.timed_out:
        return {"status": "timed_out", "error": "killed at the part's limit of {} s".format(timeout_s)}
    if outcome.returncode < 0:
        try:
            name = signal.Signals(-outcome.returncode).name
        except ValueError:
            name = "signal {}".format(-outcome.returncode)
        return {"status": "killed", "error": "ended by {}".format(name)}
    error = (report or {}).get("error") or outcome.last_line or "exit status {}".format(outcome.returncode)
    return {"status": "failed", "error": error}


def write_data(task, rows, opts, child, left, sync=os.sync):
    """Writes the task's data files into `opts.workdir`, each child given
    `left()` seconds; {file: {sha256, bytes, seconds}}. A failure to write
    one raises `RuntimeError`."""
    out = {}
    for name in task.files():
        if left() <= 0:
            raise RuntimeError("the part's limit of {} s was spent before {} was written".format(opts.timeout_s, name))
        path = os.path.join(opts.workdir, name)
        report = os.path.join(opts.workdir, name + ".report.json")
        argv = opts.child_argv + ["gen", "--file", name, "--rows", str(rows), "--seed", str(opts.seed), "--out", path, "--report", report]
        t0 = time.monotonic()
        outcome = child(argv, left())
        seconds = time.monotonic() - t0
        got = _read_report(report)
        if outcome.returncode != 0 or outcome.timed_out or got is None:
            raise RuntimeError("writing {} of {} rows failed: {}".format(name, rows, _ended(outcome, got, opts.timeout_s)["error"]))
        out[name] = {"bytes": got["bytes"], "seconds": round(seconds, 3), "sha256": got["sha256"]}
    sync()
    return out


def agreement(entries):
    """Sets `answer_agrees` on each "ok" entry, and returns `answers_equal`:
    whether at least two libraries answered and every "ok" entry's answer
    is the same."""
    ok = [e for e in entries if e["status"] == "ok"]
    answered = [e for e in ok if e["answer"] is not None]
    for e in ok:
        others = [o for o in answered if o is not e]
        e["answer_agrees"] = None if e["answer"] is None or not others else any(o["answer"]["sha256"] == e["answer"]["sha256"] for o in others)
    return len(answered) >= 2 and len(answered) == len(ok) and len({e["answer"]["sha256"] for e in answered}) == 1


def run_part(task, rows, opts, child=spawn, probe=machine_mod.probe, load=machine_mod.current_loadavg, sync=os.sync, clock=time.monotonic):
    """The part of `task` at `rows` rows (the module's doc)."""
    if rows < 1:
        raise ValueError("rows is {}; it must be at least 1".format(rows))
    start = clock()

    def left():
        return opts.timeout_s - (clock() - start)

    machine = probe()
    try:
        files, unwritten = write_data(task, rows, opts, child, left, sync), None
    except RuntimeError as e:
        files, unwritten = {}, "the data was not written: {}".format(e)
    entries = []
    for library in opts.libraries:
        if unwritten:
            entries.append({"error": unwritten, "library": library, "loadavg_after": None, "loadavg_before": None, "status": "failed", "task": task.id})
            continue
        report = os.path.join(opts.workdir, library + ".report.json")
        argv = opts.child_argv + [
            "child",
            "--library", library,
            "--task", task.id,
            "--data-dir", opts.workdir,
            "--runs", str(opts.runs),
            "--threads", str(opts.threads),
            "--report", report,
        ]
        if left() <= 0:
            entries.append({"error": "the part's limit of {} s was spent before it started".format(opts.timeout_s), "library": library, "loadavg_after": None, "loadavg_before": None, "status": "timed_out", "task": task.id})
            continue
        before = load()
        outcome = child(argv, left())
        after = load()
        got = _read_report(report)
        if outcome.returncode == 0 and not outcome.timed_out and got is not None and "error" not in got:
            entry = dict(got)
            entry["status"] = "ok"
        else:
            entry = {"library": library, "task": task.id}
            entry.update(_ended(outcome, got, opts.timeout_s))
        entry["loadavg_before"] = before
        entry["loadavg_after"] = after
        entries.append(entry)
    equal = agreement(entries)
    return {
        "answers_equal": equal,
        "entries": entries,
        "files": files,
        "format": FORMAT,
        "libraries": list(opts.libraries),
        "machine": machine,
        "rows": rows,
        "run_id": opts.run_id,
        "runs": opts.runs,
        "seed": opts.seed,
        "task": task.id,
        "timeout_s": opts.timeout_s,
        "versions": versions(),
    }


def versions():
    """The versions of Python, numpy and pyarrow this harness runs with."""
    return {"numpy": numpy.__version__, "pyarrow": pyarrow.__version__, "python": platform.python_version()}
