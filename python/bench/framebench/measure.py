"""One library's runs of one task, in a process of their own (the child that
run.py starts): the clock, the memory and the answer.

`measure(library, task, data_dir, runs, threads, clock, memory)`:

1. imports the library and, for komira, opens a `Session(threads=threads)`
   (pandas and polars have no worker-count setting here; polars sizes its
   pool from the CPUs it may use);
2. reads the task's `inputs` from their Parquet files into the library's
   memory (`load_s`), untimed by the runs;
3. resets the process's peak resident set (`memory.reset_peak()`), runs the
   task once, the cold run (`cold_ns`), reads the peak (`peak_rss_bytes`)
   and drops the answer;
4. resets the peak again and runs the task `runs` more times, the warm runs
   (`warm_ns`, in order), dropping each answer before the next run, and reads
   the peak of those (`peak_rss_warm_bytes`);
5. turns the last warm run's answer into the canonical answer and its digest
   (answer.py), after every timed span: `answer` is {rows, sha256}, or None
   with `answer_error` the exception's `Type: message` when the answer is not
   the task's (the timings are kept either way).

Each run is timed by `clock` (nanoseconds; `time.perf_counter_ns`) from the
call to the library to its materialized answer: a pandas or polars
DataFrame, or komira's answer read whole into a `pyarrow.Table`. The report
names the library's version, the types it gave the input columns
(`input_dtypes`: pandas reads a Parquet date32 column as Python date
objects, as its `read_parquet` does by default), the threads it uses (`threads`, below), the
resident set after the load (`rss_after_load_bytes`) and how the peaks were
read (`peak_scope`: "task" when the kernel reset the peak, "process" when it
could not and the peaks are the whole process's).

`threads` is what each library runs its work on: for komira the Session's
worker count; for polars `polars.thread_pool_size()`; for pandas 1, the
operations of a DataFrame being single-threaded, with `io_threads` pyarrow's
pool (`pyarrow.cpu_count()`), which `pandas.read_parquet` reads with.

`ProcMemory(proc)` reads and resets the peak through /proc/self: writing
"5" to `clear_refs` resets `VmHWM` (Linux 4.0 and later), and `status`
holds `VmHWM` and `VmRSS`.
"""

import gc
import importlib
import os

from . import answer as answer_mod
from . import tasks as tasks_mod


class ProcMemory:
    """The resident set of this process, read from `proc` (/proc/self)."""

    def __init__(self, proc="/proc/self"):
        self.proc = proc

    def _status(self, field):
        with open(os.path.join(self.proc, "status"), encoding="ascii") as f:
            for line in f:
                key, _, value = line.partition(":")
                if key == field:
                    return int(value.split()[0]) * 1024
        raise ValueError("{}/status has no {}".format(self.proc, field))

    def reset_peak(self):
        """Resets the peak to the current resident set; False when the kernel
        refuses."""
        try:
            with open(os.path.join(self.proc, "clear_refs"), "w", encoding="ascii") as f:
                f.write("5")
            return True
        except OSError:
            return False

    def peak(self):
        """The peak resident set since the last reset, in bytes."""
        return self._status("VmHWM")

    def rss(self):
        """The resident set now, in bytes."""
        return self._status("VmRSS")


class Library:
    """One library as the runs use it: its module, how it loads a table from
    Parquet, its version and threads."""

    def __init__(self, name, threads):
        if name not in tasks_mod.LIBRARIES:
            raise ValueError("no library {}; the libraries are {}".format(name, ", ".join(tasks_mod.LIBRARIES)))
        self.name = name
        self.module = importlib.import_module(name)
        self.session = None
        if name == "komira":
            self.session = self.module.Session(threads=threads)
            self._threads = threads
        elif name == "polars":
            self._threads = self.module.thread_pool_size()
        else:
            # pandas reads Parquet through pyarrow.parquet, which it imports on
            # first use: imported here, so no run times the import.
            importlib.import_module("pyarrow.parquet")
            self._threads = 1

    def version(self):
        return self.module.__version__

    def threads(self):
        out = {"threads": self._threads}
        if self.name == "pandas":
            import pyarrow

            out["io_threads"] = pyarrow.cpu_count()
        return out

    def dtypes(self, tables):
        """{table: {column: the library's type of it}} of the loaded inputs;
        komira's are its Arrow types."""
        if self.name == "komira":
            return {t: {f.name: str(f.type) for f in self.session.sql("SELECT * FROM {} LIMIT 0".format(t)).to_arrow().schema} for t in tables}
        return {t: {str(k): str(v) for k, v in dict(zip(df.columns, df.dtypes)).items()} for t, df in tables.items()}

    def load(self, table, path):
        """The table `table` read from the Parquet file `path` into memory."""
        if self.name == "pandas":
            return self.module.read_parquet(path)
        if self.name == "polars":
            return self.module.read_parquet(path)
        self.session.register_parquet(table + "_file", path)
        self.session.register(table, self.session.sql("SELECT * FROM {}_file".format(table)))
        return table

    def call(self, task, tables, path):
        """Runs `task` once; its materialized answer."""
        target = self.session if self.name == "komira" else self.module
        return tasks_mod.CODE[self.name][task.id](target, tables, path)


def _timed(clock, fn):
    t0 = clock()
    result = fn()
    return result, clock() - t0


def measure(library, task, data_dir, runs, threads, clock, memory):
    """The report of `library`'s runs of `task` (the module's doc)."""
    if runs < 1:
        raise ValueError("runs is {}; it must be at least 1".format(runs))
    lib = Library(library, threads)
    t0 = clock()
    tables = {t: lib.load(t, os.path.join(data_dir, t + ".parquet")) for t in task.inputs}
    load_ns = clock() - t0
    gc.collect()
    path = os.path.join(data_dir, task.reads) if task.reads else ""
    rss_loaded = memory.rss()
    scope = "task" if memory.reset_peak() else "process"
    result, cold_ns = _timed(clock, lambda: lib.call(task, tables, path))
    peak_cold = memory.peak()
    del result
    gc.collect()
    memory.reset_peak()
    warm_ns = []
    for i in range(runs):
        result, ns = _timed(clock, lambda: lib.call(task, tables, path))
        warm_ns.append(ns)
        if i + 1 < runs:
            del result
    peak_warm = memory.peak()
    try:
        canon = answer_mod.canonical(answer_mod.to_arrow(library, result), task)
        checked = {"rows": canon.num_rows, "sha256": answer_mod.digest(canon, task)}
        check_error = None
    except Exception as e:
        checked, check_error = None, "{}: {}".format(type(e).__name__, e)
    return {
        "answer": checked,
        "answer_error": check_error,
        "input_dtypes": lib.dtypes(tables),
        "cold_ns": cold_ns,
        "library": library,
        "load_ns": load_ns,
        "peak_rss_bytes": peak_cold,
        "peak_rss_warm_bytes": peak_warm,
        "peak_scope": scope,
        "rss_after_load_bytes": rss_loaded,
        "task": task.id,
        "threads": lib.threads(),
        "version": lib.version(),
        "warm_ns": warm_ns,
    }
