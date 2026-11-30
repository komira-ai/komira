"""The unit tests of the benchmark harness (python/bench/BUCK,
`framebench_test`), run in the benchmark's own environment, with no child
process and nothing read from the machine: the clock, the memory, the
children and the machine are the test's own.

    <prefix>/bin/python3.13 -I test_framebench.py --site <dir> [--host-lib <lib>]...
        --libraries <name,...> --runs <n> --seed <n> --sizes <n,...> --tasks <id,...>
        --catalogue <catalogue.json> --lib <dir> --main <bench_main.py>
        --results <results.json>

`--libraries`, `--runs`, `--seed`, `--sizes` and `--tasks` are
python/bench/defs.bzl's;
`--results` is the committed results document. Every `test_*` function
runs; a failing one is named, and the first failure is raised.
"""

import ctypes
import contextlib
import importlib.util
import io
import json
import os
import shutil
import signal
import sys
import tempfile
import traceback

OPTS = {}


def parse(argv):
    opts = {"host_lib": []}
    i = 0
    while i < len(argv):
        flag = argv[i]
        if i + 1 >= len(argv):
            raise SystemExit("test_framebench: {} needs a value".format(flag))
        if flag == "--host-lib":
            opts["host_lib"].append(argv[i + 1])
        else:
            opts[flag[2:]] = argv[i + 1]
        i += 2
    for k in ("catalogue", "lib", "libraries", "main", "results", "runs", "seed", "sizes", "tasks"):
        if k not in opts:
            raise SystemExit("test_framebench: --{} is required".format(k))
    return opts


def raises(kind, fn, message):
    """Holds `fn()` to raise `kind` with exactly `message`."""
    try:
        fn()
    except kind as e:
        assert str(e) == message, "raised {!r}, expected {!r}".format(str(e), message)
        return
    raise AssertionError("did not raise {}: {}".format(kind.__name__, message))


def scratch():
    """A new empty directory below the working directory (the run's own)."""
    return tempfile.mkdtemp(dir=os.getcwd())


def sizes():
    return [int(s) for s in OPTS["sizes"].split(",")]


# ---- the run's constants ------------------------------------------------------


def test_tasks_are_the_runs_tasks_in_order():
    from framebench import tasks

    assert [t.id for t in tasks.TASKS] == OPTS["tasks"].split(","), (OPTS["tasks"], [t.id for t in tasks.TASKS])


def test_libraries_are_the_runs_libraries_in_order():
    from framebench import tasks

    assert list(tasks.LIBRARIES) == OPTS["libraries"].split(","), (OPTS["libraries"], tasks.LIBRARIES)


def test_every_task_is_a_catalogue_entry():
    from framebench import tasks

    with open(OPTS["catalogue"], encoding="utf-8") as f:
        catalogue = json.load(f)
    entries = catalogue if isinstance(catalogue, list) else catalogue.get("tasks", catalogue.get("entries"))
    slugs = {e["slug"] for e in entries}
    for t in tasks.TASKS:
        assert t.catalogue in slugs, t.catalogue


def test_the_run_publishes_enough_runs_and_three_sizes():
    from framebench import results

    assert int(OPTS["runs"]) >= results.MIN_RUNS
    assert sizes() == [1000000, 10000000, 100000000]


def test_every_library_has_code_for_every_task():
    from framebench import tasks

    for lib in tasks.LIBRARIES:
        assert sorted(tasks.CODE[lib]) == sorted(t.id for t in tasks.TASKS), lib


def test_task_names_the_tasks_when_unknown():
    from framebench import tasks

    raises(ValueError, lambda: tasks.task("pivot"), "no task pivot; the tasks are groupby_sum, filter_project, join, read_csv, read_parquet, sort, topn_per_group")


def test_task_files():
    from framebench import tasks

    assert tasks.task("join").files() == ("lineitem.parquet", "orders.parquet")
    assert tasks.task("read_csv").files() == ("lineitem.csv",)
    assert tasks.task("sort").files() == ("lineitem.parquet",)


def test_task_keys_are_int64_answer_columns():
    from framebench import tasks

    for t in tasks.TASKS:
        types = dict(t.answer)
        for k in t.key:
            assert types.get(k) == "int64", (t.id, k)
        for _, kind in t.answer:
            assert kind in tasks.TYPES, (t.id, kind)


def test_komira_reads_the_path_as_a_quoted_string():
    from framebench import tasks

    assert tasks.komira_sql("read_csv", "/d/it's.csv") == "SELECT * FROM read_csv('/d/it''s.csv')"
    assert tasks.komira_sql("read_parquet", "/d/l.parquet") == "SELECT * FROM read_parquet('/d/l.parquet')"
    assert "BETWEEN 1 AND 3" in tasks.komira_sql("topn_per_group", "")


# ---- data ---------------------------------------------------------------------


def test_lineitem_rows_are_in_key_order():
    from framebench import data

    t = data.lineitem_chunk(7, 10, 0)
    assert t.column("l_orderkey").to_pylist() == [1, 1, 1, 1, 2, 2, 2, 2, 3, 3]
    assert t.column("l_linenumber").to_pylist() == [1, 2, 3, 4, 1, 2, 3, 4, 1, 2]
    assert t.schema == data.LINEITEM


def test_lineitem_values_are_in_their_ranges():
    import numpy as np

    from framebench import data

    t = data.lineitem_chunk(7, 6000, 0)
    assert t.num_rows == 6000
    for c in t.columns:
        assert c.null_count == 0
    supp = t.column("l_suppkey").to_numpy()
    assert supp.min() >= 1 and supp.max() <= data.suppliers(6000) == 10
    q = t.column("l_quantity").to_numpy()
    assert q.min() >= 1 and q.max() <= 50 and (q == np.round(q)).all()
    cents = t.column("l_extendedprice").to_numpy() * 100
    assert (np.abs(cents - np.round(cents)) < 1e-6).all()
    assert (t.column("l_extendedprice").to_numpy() >= 900 * q - 1e-9).all()
    d = t.column("l_discount").to_numpy()
    assert d.min() >= 0 and d.max() <= 0.1 + 1e-12
    assert set(t.column("l_returnflag").to_pylist()) <= set(data.RETURN_FLAGS)
    assert set(t.column("l_shipmode").to_pylist()) == set(data.SHIP_MODES)
    days = t.column("l_shipdate").to_pylist()
    assert min(days) >= data.FIRST_DAY and (max(days) - data.FIRST_DAY).days < data.DAYS


def test_orders_have_one_row_per_order():
    from framebench import data

    assert data.orders_count(10) == 3
    t = data.orders_chunk(7, 10, 0)
    assert t.column("o_orderkey").to_pylist() == [1, 2, 3]
    assert t.schema == data.ORDERS
    assert all(1 <= c <= data.customers(10) for c in t.column("o_custkey").to_pylist())
    assert set(t.column("o_orderpriority").to_pylist()) <= set(data.PRIORITIES)


def test_counts_have_floors():
    from framebench import data

    assert data.suppliers(1) == 10 and data.suppliers(6000000) == 10000
    assert data.customers(1) == 10 and data.customers(4000) == 100


def test_chunks_split_at_chunk_rows():
    from framebench import data

    rows = data.CHUNK_ROWS + 5
    got = [t.num_rows for t in data.chunks("lineitem", 7, rows)]
    assert got == [data.CHUNK_ROWS, 5]
    second = data.lineitem_chunk(7, rows, 1)
    assert second.column("l_orderkey")[0].as_py() == data.CHUNK_ROWS // 4 + 1
    raises(ValueError, lambda: data.lineitem_chunk(7, rows, 2), "lineitem of {} rows has no chunk 2".format(rows))
    raises(ValueError, lambda: data.orders_chunk(7, 8, 1), "orders of 2 rows has no chunk 1")
    raises(ValueError, lambda: list(data.chunks("parts", 7, 8)), "no table parts")


def test_a_chunk_depends_on_the_seed_and_not_on_the_row_count():
    from framebench import data

    a = data.lineitem_chunk(7, 4000, 0)
    b = data.lineitem_chunk(7, 4000, 0)
    c = data.lineitem_chunk(8, 4000, 0)
    assert a.equals(b)
    assert not a.column("l_suppkey").equals(c.column("l_suppkey"))


def test_the_same_seed_writes_the_same_bytes():
    from framebench import data

    d = scratch()
    paths = {}
    for name, seed in (("a", 7), ("b", 7), ("c", 8)):
        for f in data.FILES:
            p = os.path.join(d, name + "." + f)
            data.write(p, f, seed, 3000)
            paths[(name, f)] = data.sha256_file(p)
    for f in data.FILES:
        assert paths[("a", f)] == paths[("b", f)], f
        assert paths[("a", f)][0] != paths[("c", f)][0], f
        assert paths[("a", f)][1] > 0
    shutil.rmtree(d)


def test_write_names_the_files_when_unknown():
    from framebench import data

    raises(ValueError, lambda: data.write("x", "lineitem.json", 7, 10), "no data file lineitem.json; the files are lineitem.csv, lineitem.parquet, orders.parquet")


def test_the_csv_and_the_parquet_file_hold_the_same_table():
    import pyarrow.csv as pacsv
    import pyarrow.parquet as pq

    from framebench import answer, data, tasks

    d = scratch()
    data.write(os.path.join(d, "l.csv"), "lineitem.csv", 7, 2500)
    data.write(os.path.join(d, "l.parquet"), "lineitem.parquet", 7, 2500)
    t = tasks.task("read_csv")
    from_csv = answer.canonical(pacsv.read_csv(os.path.join(d, "l.csv")), t)
    from_parquet = answer.canonical(pq.read_table(os.path.join(d, "l.parquet")), t)
    assert answer.digest(from_csv, t) == answer.digest(from_parquet, t)
    assert from_parquet.num_rows == 2500
    shutil.rmtree(d)


def test_sha256_file_of_an_empty_file():
    from framebench import data

    d = scratch()
    p = os.path.join(d, "e")
    open(p, "wb").close()
    assert data.sha256_file(p) == ("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", 0)
    shutil.rmtree(d)


# ---- answer -------------------------------------------------------------------


def _answer_task(ordered=False):
    from framebench import tasks

    return tasks.Task(
        id="t",
        catalogue="c",
        question="q",
        inputs=(),
        reads="",
        answer=(("k", "int64"), ("v", "float64"), ("s", "string"), ("d", "date32")),
        ordered=ordered,
        key=("k",),
    )


def _table(k, v, s, d):
    import datetime

    import pyarrow as pa

    return pa.table({
        "k": pa.array(k, pa.int32()),
        "v": pa.array(v, pa.float64()),
        "s": pa.array(s, pa.large_string()),
        "d": pa.array([datetime.datetime(2026, 9, x) for x in d], pa.timestamp("ms")),
    })


def test_canonical_casts_orders_and_rounds():
    import datetime

    import pyarrow as pa

    from framebench import answer

    t = _answer_task()
    got = answer.canonical(_table([2, 1], [1.000004, -0.00001], ["b", "a"], [2, 1]).select(["s", "d", "v", "k"]), t)
    assert got.schema == pa.schema([("k", pa.int64()), ("v", pa.float64()), ("s", pa.string()), ("d", pa.date32())])
    assert got.to_pylist() == [
        {"k": 1, "v": 0.0, "s": "a", "d": datetime.date(2026, 9, 1)},
        {"k": 2, "v": 1.0, "s": "b", "d": datetime.date(2026, 9, 2)},
    ]
    assert str(got.column("v")[0].as_py()) == "0.0"


def test_canonical_keeps_the_order_of_an_ordered_answer():
    from framebench import answer

    got = answer.canonical(_table([2, 1], [1.0, 2.0], ["b", "a"], [2, 1]), _answer_task(ordered=True))
    assert got.column("k").to_pylist() == [2, 1]


def test_canonical_refuses_missing_and_extra_columns():
    from framebench import answer

    t = _answer_task()
    full = _table([1], [1.0], ["a"], [1])
    raises(answer.WrongAnswer, lambda: answer.canonical(full.drop_columns(["d"]), t), "the answer's columns are ['k', 'v', 's'], the task's are ['k', 'v', 's', 'd']")
    raises(answer.WrongAnswer, lambda: answer.canonical(full.append_column("x", full.column("k")), t), "the answer's columns are ['k', 'v', 's', 'd', 'x'], the task's are ['k', 'v', 's', 'd']")


def test_canonical_refuses_a_column_of_the_wrong_type():
    import pyarrow as pa

    from framebench import answer

    t = _answer_task()
    bad = _table([1], [1.0], ["a"], [1]).set_column(0, "k", pa.array(["x"]))
    try:
        answer.canonical(bad, t)
    except answer.WrongAnswer as e:
        assert str(e).startswith("column k of type string is not a int64: "), str(e)
    else:
        raise AssertionError("a string key was taken as int64")


def test_canonical_decodes_dictionaries_and_views():
    import pyarrow as pa

    from framebench import answer

    t = _answer_task()
    base = _table([1, 2], [1.0, 2.0], ["a", "b"], [1, 2])
    dict_s = base.set_column(2, "s", pa.array(["a", "b"]).dictionary_encode())
    view_s = base.set_column(2, "s", pa.array(["a", "b"], pa.string_view()))
    want = answer.digest(answer.canonical(base, t), t)
    assert answer.digest(answer.canonical(dict_s, t), t) == want
    assert answer.digest(answer.canonical(view_s, t), t) == want


def test_digest_tells_answers_apart():
    from framebench import answer

    t = _answer_task()

    def d(*cols):
        return answer.digest(answer.canonical(_table(*cols), t), t)

    base = d([1, 2], [1.0, 2.0], ["a", "b"], [1, 2])
    assert d([2, 1], [2.0, 1.0], ["b", "a"], [2, 1]) == base
    assert d([1, 2], [1.0, 2.0001], ["a", "b"], [1, 2]) != base
    assert d([1, 2], [1.0, 2.0], ["a", "c"], [1, 2]) != base
    assert d([1, 2], [1.0, 2.0], ["ab", ""], [1, 2]) != d([1, 2], [1.0, 2.0], ["a", "b"], [1, 2])
    assert d([1, 2], [1.0, 2.0], ["a", "b"], [1, 3]) != base
    assert d([1], [1.0], ["a"], [1]) != base
    assert d([1, 2], [1.0, 2.00000001], ["a", "b"], [1, 2]) == base


def test_digest_tells_nulls_apart():
    import pyarrow as pa

    from framebench import answer

    t = _answer_task(ordered=True)
    base = _table([1, 2], [1.0, 2.0], ["", "b"], [1, 2])
    nulls = base.set_column(2, "s", pa.array([None, "b"], pa.string()))
    zero = base.set_column(1, "v", pa.array([0.0, 2.0]))
    null_v = base.set_column(1, "v", pa.array([None, 2.0]))
    assert answer.digest(answer.canonical(base, t), t) != answer.digest(answer.canonical(nulls, t), t)
    assert answer.digest(answer.canonical(zero, t), t) != answer.digest(answer.canonical(null_v, t), t)


def test_digest_does_not_depend_on_chunks_or_slices():
    import pyarrow as pa

    from framebench import answer

    t = _answer_task(ordered=True)
    base = _table(list(range(10)), [float(x) for x in range(10)], [str(x) for x in range(10)], [1] * 10)
    chunked = pa.concat_tables([base.slice(0, 3), base.slice(3, 7)])
    sliced = pa.concat_tables([base, base]).slice(10, 10)
    want = answer.digest(answer.canonical(base, t), t)
    assert answer.digest(answer.canonical(chunked, t), t) == want
    assert answer.digest(answer.canonical(sliced, t), t) == want


def test_digest_crosses_its_slices():
    import pyarrow as pa

    from framebench import answer, tasks

    t = tasks.Task("t", "c", "q", (), "", (("k", "int64"),), True, ("k",))
    n = answer.DIGEST_ROWS + 3
    a = pa.table({"k": pa.array(range(n), pa.int64())})
    b = pa.table({"k": pa.array(list(range(n - 1)) + [0], pa.int64())})
    assert answer.digest(a, t) != answer.digest(b, t)


def test_is_sorted():
    import pyarrow as pa

    from framebench import answer

    def s(a, b):
        return answer.is_sorted(pa.table({"a": pa.array(a, pa.int64()), "b": pa.array(b, pa.int64())}), ("a", "b"))

    assert s([], [])
    assert s([1], [9])
    assert s([1, 1, 2], [1, 1, 0])
    assert not s([1, 1, 2], [2, 1, 0])
    assert not s([2, 1], [0, 0])


def test_to_arrow_of_each_library():
    import pandas as pd
    import polars as pl
    import pyarrow as pa

    from framebench import answer

    df = pd.DataFrame({"a": [1, 2]}, index=[5, 6])
    assert answer.to_arrow("pandas", df).column_names == ["a"]
    assert answer.to_arrow("polars", pl.DataFrame({"a": [1, 2]})).column("a").to_pylist() == [1, 2]
    t = pa.table({"a": [1]})
    assert answer.to_arrow("komira", t) is t
    raises(ValueError, lambda: answer.to_arrow("duckdb", t), "no library duckdb")


# ---- machine ------------------------------------------------------------------

_CPUINFO = """processor\t: 0
model name\t: Test CPU 9000
physical id\t: 0
core id\t: 0

processor\t: 1
model name\t: Test CPU 9000
physical id\t: 0
core id\t: 0

processor\t: 2
model name\t: Test CPU 9000
physical id\t: 1
core id\t: 0
"""

_MOUNTINFO = """22 1 0:21 / / rw,relatime - overlay overlay rw
30 22 259:1 / /komira-test-mount rw,relatime - ext4 /dev/nvme0n1p1 rw
31 22 259:2 / /komira-test-mount\\040two rw,relatime - xfs /dev/sdb1 rw
garbage line
"""


class _Vfs:
    f_bavail = 10
    f_blocks = 40
    f_frsize = 4096


class _Uname:
    release = "6.0.0-test"


def _fake_root(files):
    root = scratch()
    for rel, text in files.items():
        os.makedirs(os.path.dirname(os.path.join(root, rel)), exist_ok=True)
        with open(os.path.join(root, rel), "w", encoding="utf-8") as f:
            f.write(text)
    return root


def test_probe_reads_the_machine_below_its_root():
    from framebench import machine

    root = _fake_root({
        "etc/os-release": 'NAME="X"\nPRETTY_NAME="Test Linux 1"\n',
        "proc/cpuinfo": _CPUINFO,
        "proc/loadavg": "0.50 1.25 2.00 1/100 42\n",
        "proc/meminfo": "MemTotal:       1000 kB\nMemAvailable:    600 kB\nHugePages_Total: 0\n",
        "proc/self/mountinfo": _MOUNTINFO,
        "sys/fs/cgroup/cpu.max": "150000 100000\n",
        "sys/fs/cgroup/memory.max": "max\n",
    })
    got = machine.probe(root=root, cwd=root, affinity={0, 1, 2}, statvfs=lambda p: _Vfs(), uname=_Uname)
    assert got == {
        "affinity_cpus": 3,
        "cgroup_cpu_max": "150000 100000",
        "cgroup_memory_max": "max",
        "cpu_model": "Test CPU 9000",
        "disk": {"free_bytes": 40960, "fstype": "overlay", "source": "overlay", "total_bytes": 163840},
        "kernel": "6.0.0-test",
        "loadavg": [0.5, 1.25, 2.0],
        "logical_cpus": 3,
        "mem_available_bytes": 600 * 1024,
        "mem_total_bytes": 1000 * 1024,
        "os": "Test Linux 1",
        "physical_cores": 2,
        "threads": 2,
    }, got
    assert machine.current_loadavg(root) == [0.5, 1.25, 2.0]
    stable = machine.stable(got)
    assert "loadavg" not in stable and "disk" not in stable and "mem_available_bytes" not in stable
    assert stable["cpu_model"] == "Test CPU 9000"
    shutil.rmtree(root)


def test_probe_of_a_root_with_nothing_in_it():
    from framebench import machine

    root = scratch()
    got = machine.probe(root=root, cwd=root, affinity={0, 1}, statvfs=lambda p: _Vfs(), uname=_Uname)
    assert got["cpu_model"] == "" and got["logical_cpus"] == 0 and got["physical_cores"] is None
    assert got["cgroup_cpu_max"] is None and got["cgroup_memory_max"] is None
    assert got["mem_total_bytes"] is None and got["mem_available_bytes"] is None
    assert got["disk"]["fstype"] is None and got["os"] == "" and got["loadavg"] is None
    assert got["threads"] == 2
    shutil.rmtree(root)


def test_available_threads():
    from framebench import machine

    assert machine.available_threads(8, None) == 8
    assert machine.available_threads(8, "max 100000") == 8
    assert machine.available_threads(8, "200000 100000") == 2
    assert machine.available_threads(8, "150000 100000") == 2
    assert machine.available_threads(2, "800000 100000") == 2
    assert machine.available_threads(8, "1000 100000") == 1
    assert machine.available_threads(8, "100000 0") == 8
    assert machine.available_threads(8, "x y") == 8
    assert machine.available_threads(0, None) == 1


def test_mount_of_takes_the_longest_mount_point():
    from framebench import machine

    assert machine.mount_of(_MOUNTINFO, "/komira-test-mount/a/b") == ("ext4", "/dev/nvme0n1p1")
    assert machine.mount_of(_MOUNTINFO, "/komira-test-mount") == ("ext4", "/dev/nvme0n1p1")
    assert machine.mount_of(_MOUNTINFO, "/komira-test-mount two/x") == ("xfs", "/dev/sdb1")
    assert machine.mount_of(_MOUNTINFO, "/komira-test-mountain") == ("overlay", "overlay")
    assert machine.mount_of("", "/x") == (None, None)


def test_small_readers():
    from framebench import machine

    assert machine.loadavg("1 2") is None
    assert machine.loadavg("a b c") is None
    assert machine.meminfo("MemTotal: 5 MB\nX: 3 kB\n") == {"X": 3072}
    assert machine.os_name("ID=x\n") == ""
    assert machine.cpuinfo("processor : 0\n") == ("", 1, None)


# ---- measure ------------------------------------------------------------------


class _Clock:
    """A clock that advances 10 ns on every read."""

    def __init__(self):
        self.now = 0

    def __call__(self):
        self.now += 10
        return self.now


class _Memory:
    """A memory reader whose peaks are the test's: each reset adds 1000 to the
    next peak; `resets` is whether the kernel takes the reset."""

    def __init__(self, resets):
        self.resets = resets
        self.count = 0

    def reset_peak(self):
        self.count += 1
        return self.resets

    def peak(self):
        return 1000 * self.count

    def rss(self):
        return 77


def _data_dir(rows, files):
    from framebench import data

    d = scratch()
    for f in files:
        data.write(os.path.join(d, f), f, 7, rows)
    return d


def test_measure_times_the_cold_run_apart_from_the_warm_runs():
    import pyarrow as pa
    import pyarrow.parquet as pq

    from framebench import answer, data, measure, tasks

    t = tasks.task("groupby_sum")
    d = _data_dir(1200, t.files())
    report = measure.measure("pandas", t, d, 3, 2, _Clock(), _Memory(True))
    # Reads: two around the load, then two around each run.
    assert report["load_ns"] == 10
    assert report["cold_ns"] == 10
    assert report["warm_ns"] == [10, 10, 10]
    assert report["peak_rss_bytes"] == 1000 and report["peak_rss_warm_bytes"] == 2000
    assert report["peak_scope"] == "task" and report["rss_after_load_bytes"] == 77
    assert report["threads"]["threads"] == 1 and report["threads"]["io_threads"] >= 1
    assert report["library"] == "pandas" and report["task"] == "groupby_sum"
    assert report["answer_error"] is None
    assert sorted(report["input_dtypes"]["lineitem"]) == sorted(data.LINEITEM.names)
    table = pq.read_table(os.path.join(d, "lineitem.parquet"))
    sums = table.group_by("l_suppkey").aggregate([("l_extendedprice", "sum")])
    want = pa.table({"l_suppkey": sums.column("l_suppkey"), "total": sums.column("l_extendedprice_sum")})
    canon = answer.canonical(want, t)
    assert report["answer"] == {"rows": canon.num_rows, "sha256": answer.digest(canon, t)}
    shutil.rmtree(d)


def test_measure_says_when_the_peak_is_the_whole_process():
    from framebench import measure, tasks

    t = tasks.task("read_parquet")
    d = _data_dir(500, t.files())
    report = measure.measure("polars", t, d, 1, 2, _Clock(), _Memory(False))
    assert report["peak_scope"] == "process"
    assert report["load_ns"] == 10 and len(report["warm_ns"]) == 1
    assert report["answer"]["rows"] == 500
    assert report["threads"]["threads"] >= 1 and "io_threads" not in report["threads"]
    shutil.rmtree(d)


def test_measure_of_komira_uses_the_threads_given():
    from framebench import measure, tasks

    t = tasks.task("join")
    d = _data_dir(800, t.files())
    report = measure.measure("komira", t, d, 1, 3, _Clock(), _Memory(True))
    assert report["threads"] == {"threads": 3}
    assert report["input_dtypes"]["orders"] == {"o_orderkey": "int64", "o_custkey": "int64", "o_orderdate": "date32[day]", "o_orderpriority": "string", "o_totalprice": "double"}, report["input_dtypes"]
    assert report["answer"]["rows"] == 800
    shutil.rmtree(d)


def test_measure_keeps_the_timings_of_an_answer_that_is_not_the_tasks():
    from framebench import measure, tasks

    t = tasks.Task("groupby_sum", "c", "q", ("lineitem",), "", (("x", "int64"),), False, ("x",))
    d = _data_dir(600, t.files())
    report = measure.measure("polars", t, d, 2, 2, _Clock(), _Memory(True))
    assert report["answer"] is None
    assert report["answer_error"] == "WrongAnswer: the answer's columns are ['l_suppkey', 'total'], the task's are ['x']", report["answer_error"]
    assert report["warm_ns"] == [10, 10] and report["cold_ns"] == 10
    shutil.rmtree(d)


def test_measure_refuses_no_runs_and_unknown_libraries():
    from framebench import measure, tasks

    t = tasks.task("sort")
    raises(ValueError, lambda: measure.measure("pandas", t, ".", 0, 1, _Clock(), _Memory(True)), "runs is 0; it must be at least 1")
    raises(ValueError, lambda: measure.measure("duckdb", t, ".", 1, 1, _Clock(), _Memory(True)), "no library duckdb; the libraries are pandas, polars, komira")


def test_proc_memory_reads_and_resets_through_its_directory():
    from framebench import measure

    root = _fake_root({"status": "Name:\tx\nVmHWM:\t   2048 kB\nVmRSS:\t   1024 kB\n", "clear_refs": ""})
    m = measure.ProcMemory(root)
    assert m.peak() == 2048 * 1024 and m.rss() == 1024 * 1024
    assert m.reset_peak()
    with open(os.path.join(root, "clear_refs"), encoding="ascii") as f:
        assert f.read() == "5"
    assert not measure.ProcMemory(os.path.join(root, "none")).reset_peak()
    empty = _fake_root({"status": "Name:\tx\n"})
    raises(ValueError, lambda: measure.ProcMemory(empty).peak(), "{}/status has no VmHWM".format(empty))
    shutil.rmtree(root)
    shutil.rmtree(empty)


# ---- run ----------------------------------------------------------------------


class _Children:
    """Children of the test's: `gen` writes its report; `child` writes the
    report or ends as `plan[library]` says: ("ok", digest), ("raise", error),
    ("exit", last line), ("signal", n) or ("timeout",)."""

    def __init__(self, plan, gen_ok=True):
        self.plan = plan
        self.gen_ok = gen_ok
        self.calls = []
        self.given = []
        self.clock = None
        self.takes = {}

    def __call__(self, argv, timeout_s):
        from framebench import run

        self.calls.append(argv)
        self.given.append(timeout_s)
        if self.clock is not None:
            self.clock.now += self.takes.get(argv[1], 0)
        command = argv[1] if argv[0] == "main" else None
        assert command in ("gen", "child"), argv
        args = dict(zip(argv[2::2], argv[3::2]))
        if command == "gen":
            if not self.gen_ok:
                return run.Outcome(1, False, "OSError: disk full")
            with open(args["--report"], "w", encoding="utf-8") as f:
                json.dump({"bytes": 5, "sha256": "f" * 64}, f)
            return run.Outcome(0, False, "")
        lib = args["--library"]
        kind = self.plan[lib]
        if kind[0] == "ok":
            with open(args["--report"], "w", encoding="utf-8") as f:
                json.dump({"library": lib, "task": args["--task"], "answer": {"rows": 3, "sha256": kind[1]}, "answer_error": None, "input_dtypes": {}, "version": "1." + lib, "cold_ns": 5, "warm_ns": [1, 2, 3, 4, 5], "load_ns": 1, "peak_rss_bytes": 9, "peak_rss_warm_bytes": 9, "peak_scope": "task", "rss_after_load_bytes": 4, "threads": {"threads": 2}}, f)
            return run.Outcome(0, False, "")
        if kind[0] == "raise":
            with open(args["--report"], "w", encoding="utf-8") as f:
                json.dump({"error": kind[1]}, f)
            return run.Outcome(1, False, kind[1])
        if kind[0] == "exit":
            return run.Outcome(1, False, kind[1])
        if kind[0] == "signal":
            return run.Outcome(-kind[1], False, "")
        return run.Outcome(-signal.SIGKILL, True, "")


def _opts(workdir, runs=5, libraries=None):
    from framebench import run, tasks

    return run.Options(seed=7, runs=runs, timeout_s=1800, workdir=workdir, threads=2, run_id="r1", child_argv=["main"], libraries=libraries or tasks.LIBRARIES)


class _Seconds:
    """A monotonic clock of the test's: `now` seconds, moved by the
    children (`_Children.takes`)."""

    def __init__(self):
        self.now = 100.0

    def __call__(self):
        return self.now


def _part(plan, task="groupby_sum", rows=1000, gen_ok=True, libraries=None, takes=None):
    from framebench import run, tasks

    d = scratch()
    children = _Children(plan, gen_ok)
    clock = _Seconds()
    children.clock, children.takes = clock, takes or {}
    loads = iter([[1.0, 1.0, 1.0], [2.0, 2.0, 2.0]] * 3)
    synced = []
    part = run.run_part(tasks.task(task), rows, _opts(d, libraries=libraries), child=children, probe=lambda: {"probe": 1}, load=lambda: next(loads), sync=lambda: synced.append(len(children.calls)), clock=clock)
    shutil.rmtree(d)
    children.synced = synced
    return part, children


def test_a_part_runs_each_library_in_order_and_compares_the_answers():
    part, children = _part({"pandas": ("ok", "a"), "polars": ("ok", "a"), "komira": ("ok", "b")})
    assert [c[1] for c in children.calls] == ["gen", "child", "child", "child"]
    # The data is flushed once, after it is written and before any library runs.
    assert children.synced == [1]
    assert [dict(zip(c[2::2], c[3::2]))["--library"] for c in children.calls[1:]] == ["pandas", "polars", "komira"]
    child = dict(zip(children.calls[1][2::2], children.calls[1][3::2]))
    assert child["--runs"] == "5" and child["--threads"] == "2" and child["--task"] == "groupby_sum"
    assert [e["status"] for e in part["entries"]] == ["ok", "ok", "ok"]
    assert [e["answer_agrees"] for e in part["entries"]] == [True, True, False]
    assert part["answers_equal"] is False
    assert part["entries"][0]["loadavg_before"] == [1.0, 1.0, 1.0] and part["entries"][0]["loadavg_after"] == [2.0, 2.0, 2.0]
    assert part["files"] == {"lineitem.parquet": {"bytes": 5, "seconds": part["files"]["lineitem.parquet"]["seconds"], "sha256": "f" * 64}}
    assert part["machine"] == {"probe": 1}
    assert (part["task"], part["rows"], part["runs"], part["seed"], part["run_id"], part["timeout_s"], part["format"]) == ("groupby_sum", 1000, 5, 7, "r1", 1800, 1)
    assert sorted(part["versions"]) == ["numpy", "pyarrow", "python"]
    assert part["libraries"] == ["pandas", "polars", "komira"]


def test_a_part_whose_answers_all_agree():
    part, _ = _part({"pandas": ("ok", "a"), "polars": ("ok", "a"), "komira": ("ok", "a")})
    assert part["answers_equal"] is True
    assert [e["answer_agrees"] for e in part["entries"]] == [True, True, True]


def test_a_part_records_each_way_a_library_fails():
    part, _ = _part({"pandas": ("raise", "MemoryError: "), "polars": ("signal", 9), "komira": ("timeout",)})
    got = [(e["library"], e["status"], e["error"]) for e in part["entries"]]
    assert got == [
        ("pandas", "failed", "MemoryError: "),
        ("polars", "killed", "ended by SIGKILL"),
        ("komira", "timed_out", "killed at the part's limit of 1800 s"),
    ], got
    assert part["answers_equal"] is False


def test_each_child_is_given_what_is_left_of_the_parts_limit():
    part, children = _part({"pandas": ("ok", "a"), "polars": ("ok", "a"), "komira": ("ok", "a")}, takes={"gen": 300, "child": 400})
    # 1800 s for the part: the data takes 300, then each library 400.
    assert children.given == [1800, 1500, 1100, 700], children.given
    assert [e["status"] for e in part["entries"]] == ["ok", "ok", "ok"]


def test_a_library_not_started_before_the_parts_limit_is_timed_out():
    part, children = _part({"pandas": ("ok", "a"), "polars": ("ok", "a"), "komira": ("ok", "a")}, takes={"gen": 100, "child": 850})
    # pandas has 1700 s, polars 850, and komira none.
    assert children.given == [1800, 1700, 850], children.given
    assert [c[1] for c in children.calls] == ["gen", "child", "child"]
    got = [(e["library"], e["status"], e.get("error")) for e in part["entries"]]
    assert got == [("pandas", "ok", None), ("polars", "ok", None), ("komira", "timed_out", "the part's limit of 1800 s was spent before it started")], got
    assert part["entries"][2]["loadavg_before"] is None
    assert part["answers_equal"] is True


def test_data_not_written_within_the_parts_limit_fails_every_library():
    part, children = _part({}, task="join", takes={"gen": 1800})
    # lineitem.parquet takes the whole limit; orders.parquet is never started.
    assert [c[1] for c in children.calls] == ["gen"] and children.given == [1800]
    error = "the data was not written: the part's limit of 1800 s was spent before orders.parquet was written"
    assert [(e["status"], e["error"]) for e in part["entries"]] == [("failed", error)] * 3


def test_a_part_of_one_library():
    part, children = _part({"polars": ("ok", "a")}, libraries=("polars",))
    assert [dict(zip(c[2::2], c[3::2])).get("--library") for c in children.calls] == [None, "polars"]
    assert [e["library"] for e in part["entries"]] == ["polars"] and part["libraries"] == ["polars"]
    assert part["entries"][0]["answer_agrees"] is None and part["answers_equal"] is False


def test_a_failure_without_a_report_is_named_by_its_last_line_or_status():
    part, _ = _part({"pandas": ("exit", "Segfault-ish: line"), "polars": ("exit", ""), "komira": ("signal", 99)})
    got = [(e["status"], e["error"]) for e in part["entries"]]
    assert got == [("failed", "Segfault-ish: line"), ("failed", "exit status 1"), ("killed", "ended by signal 99")], got


def test_one_answer_alone_is_unchecked():
    part, _ = _part({"pandas": ("ok", "a"), "polars": ("raise", "E: x"), "komira": ("raise", "E: y")})
    assert part["entries"][0]["answer_agrees"] is None
    assert part["answers_equal"] is False


def test_a_part_whose_data_cannot_be_written_records_it_for_every_library():
    part, children = _part({}, gen_ok=False)
    assert [c[1] for c in children.calls] == ["gen"] and children.synced == []
    error = "the data was not written: writing lineitem.parquet of 1000 rows failed: OSError: disk full"
    assert [(e["library"], e["status"], e["error"]) for e in part["entries"]] == [(lib, "failed", error) for lib in ("pandas", "polars", "komira")]
    assert part["files"] == {} and part["answers_equal"] is False


def test_an_answer_that_is_not_the_tasks_agrees_with_nothing():
    from framebench import run

    entries = [
        {"status": "ok", "answer": {"rows": 1, "sha256": "a"}},
        {"status": "ok", "answer": {"rows": 1, "sha256": "a"}},
        {"status": "ok", "answer": None},
    ]
    assert run.agreement(entries) is False
    assert [e["answer_agrees"] for e in entries] == [True, True, None]
    assert run.agreement(entries[:2]) is True


def test_a_part_needs_rows():
    raises(ValueError, lambda: _part({}, rows=0), "rows is 0; it must be at least 1")


def test_a_join_part_writes_both_tables():
    part, children = _part({"pandas": ("ok", "a"), "polars": ("ok", "a"), "komira": ("ok", "a")}, task="join")
    assert sorted(part["files"]) == ["lineitem.parquet", "orders.parquet"]


# ---- results ------------------------------------------------------------------


def _parts(entries=None, split=False):
    """A run's parts: one per task and size of every library, or, `split`,
    one per task, size and library."""
    from framebench import tasks

    parts = []
    for n in sizes():
        for t in tasks.TASKS:
            es = entries(t.id, n) if entries else [
                {"library": lib, "status": "ok", "answer": {"rows": 3, "sha256": "a"}, "answer_agrees": True, "answer_error": None, "input_dtypes": {}, "version": "1." + lib, "cold_ns": 5_000_000_000, "warm_ns": [3_000_000, 1_000_000, 2_000_000, 5_000_000, 4_000_000], "load_ns": 1, "peak_rss_bytes": 9, "peak_rss_warm_bytes": 8, "peak_scope": "task", "rss_after_load_bytes": 4, "threads": {"threads": 2}}
                for lib in tasks.LIBRARIES
            ]
            files = {"lineitem.parquet": {"bytes": n, "seconds": 0.5, "sha256": "d" * 64}}
            groups = [[e] for e in es] if split else [es]
            parts += [{"answers_equal": True, "entries": g, "files": dict(files), "format": 1, "machine": {"affinity_cpus": 2, "cgroup_cpu_max": None, "cgroup_memory_max": None, "cpu_model": "m", "kernel": "k", "logical_cpus": 2, "mem_total_bytes": 1, "os": "o", "physical_cores": 1, "threads": 2, "loadavg": [float(n)]}, "rows": n, "run_id": "r1", "runs": 5, "seed": 7, "task": t.id, "timeout_s": 1800, "versions": {"numpy": "2", "pyarrow": "25", "python": "3.13"}} for g in groups]
    return parts


def test_merge_builds_the_results_document():
    from framebench import results, tasks

    doc = results.merge(list(reversed(_parts())), sizes(), "h")
    results.validate(doc, sizes(), "h")
    assert doc["versions"] == {"komira": "1.komira", "numpy": "2", "pandas": "1.pandas", "polars": "1.polars", "pyarrow": "25", "python": "3.13"}
    assert len(doc["machines"]) == 1 and doc["machines"][0]["cpu_model"] == "m"
    first = doc["results"][0]
    assert (first["task"], first["rows"], first["library"]) == (tasks.TASKS[0].id, sizes()[0], "pandas")
    assert first["runs_s"] == [0.003, 0.001, 0.002, 0.005, 0.004]
    assert first["median_s"] == 0.003 and first["min_s"] == 0.001 and first["max_s"] == 0.005
    assert first["cold_s"] == 5.0 and first["machine"] == 0
    assert doc["method"]["runs"] == 5 and doc["method"]["warmup_runs"] == 1 and doc["method"]["timeout_s"] == 1800
    assert doc["run_id"] == "r1" and doc["seed"] == 7 and doc["format"] == 1
    assert [t["id"] for t in doc["tasks"]] == [t.id for t in tasks.TASKS]
    assert len(doc["parts"]) == len(doc["tasks"]) * len(sizes())
    row = doc["parts"][0]
    assert row["machines"] == {"pandas": 0, "polars": 0, "komira": 0} and row["same_machine"] is True
    assert row["files"] == {"lineitem.parquet": {"bytes": sizes()[0], "seconds": {"pandas": 0.5, "polars": 0.5, "komira": 0.5}, "sha256": "d" * 64}}
    assert sorted(row["probes"]) == ["komira", "pandas", "polars"]


def test_merge_compares_the_answers_of_parts_of_one_library_each():
    from framebench import results, tasks

    def entries(task, n):
        out = [dict(e) for e in _parts()[0]["entries"]]
        if task == "join":
            out[2]["answer"] = {"rows": 3, "sha256": "b"}
        return out

    parts = _parts(entries, split=True)
    assert len(parts) == len(tasks.TASKS) * len(sizes()) * len(tasks.LIBRARIES)
    for p in parts:
        # Each part on its own compares nothing.
        p["answers_equal"] = False
        p["entries"][0]["answer_agrees"] = None
        p["entries"][0]["loadavg_before"] = [float(p["rows"])] * 3
    parts[1]["machine"] = dict(parts[1]["machine"], cpu_model="other")
    doc = results.merge(parts, sizes(), "h")
    results.validate(doc, sizes(), "h")
    equal = {(r["task"], r["rows"]): r["answers_equal"] for r in doc["parts"]}
    assert equal == {(t.id, n): t.id != "join" for n in sizes() for t in tasks.TASKS}, equal
    join = [r["answer_agrees"] for r in doc["results"] if r["task"] == "join"]
    assert join == [True, True, False] * len(sizes()), join
    first = doc["parts"][0]
    assert first["machines"] == {"pandas": 0, "polars": 1, "komira": 0} and first["same_machine"] is False
    assert doc["results"][0]["loadavg_before"] == [float(sizes()[0])] * 3


def test_merge_refuses_parts_of_one_task_and_size_that_wrote_different_data():
    from framebench import results, tasks

    parts = _parts(split=True)
    parts[1]["files"] = {"lineitem.parquet": {"bytes": 1, "seconds": 0.5, "sha256": "e" * 64}}
    t, n = tasks.TASKS[0].id, sizes()[0]
    raises(ValueError, lambda: results.merge(parts, sizes(), "h"), "the parts of {} at {} rows wrote different data: {} and {}".format(t, n, [("lineitem.parquet", (n, "d" * 64))], [("lineitem.parquet", (1, "e" * 64))]))
    # A part whose data was not written has no files to compare.
    parts[1]["files"] = {}
    parts[1]["entries"] = [{"library": "polars", "status": "failed", "error": "the data was not written: x"}]
    doc = results.merge(parts, sizes(), "h")
    assert doc["parts"][0]["files"]["lineitem.parquet"]["seconds"] == {"pandas": 0.5, "komira": 0.5}


def test_merge_keeps_failures_and_names_their_machine():
    from framebench import results

    def entries(task, n):
        out = _parts()[0]["entries"]
        if task == "sort" and n == sizes()[-1]:
            out[0] = {"library": "pandas", "status": "killed", "error": "ended by SIGKILL"}
        return out

    parts = _parts(entries)
    parts[-1]["machine"] = dict(parts[-1]["machine"], cpu_model="other")
    doc = results.merge(parts, sizes(), "h")
    results.validate(doc, sizes(), "h")
    killed = [r for r in doc["results"] if r["status"] != "ok"]
    assert killed == [{"error": "ended by SIGKILL", "library": "pandas", "loadavg_after": None, "loadavg_before": None, "machine": 0, "rows": sizes()[-1], "status": "killed", "task": "sort"}], killed
    assert len(doc["machines"]) == 2 and doc["results"][-1]["machine"] == 1


def test_merge_refuses_parts_that_are_not_one_run():
    from framebench import results, tasks

    parts = _parts(split=True)
    first = (tasks.TASKS[0].id, sizes()[0], "pandas")
    raises(ValueError, lambda: results.merge(parts[1:], sizes(), "h"), "the parts are not one per task, size and library: missing [{!r}], not of the run [], twice []".format(first))
    raises(ValueError, lambda: results.merge(parts + parts[:1], sizes(), "h"), "the parts are not one per task, size and library: missing [], not of the run [], twice [{!r}]".format(first))
    other = dict(parts[0], rows=5)
    raises(ValueError, lambda: results.merge(parts[1:] + [other], sizes(), "h"), "the parts are not one per task, size and library: missing [{!r}], not of the run [{!r}], twice []".format(first, (first[0], 5, "pandas")))
    renamed = [dict(p) for p in parts]
    renamed[3]["run_id"] = "r2"
    raises(ValueError, lambda: results.merge(renamed, sizes(), "h"), "the parts disagree on run_id: 'r1', 'r2'")
    old = [dict(p, format=0) for p in parts]
    raises(ValueError, lambda: results.merge(old, sizes(), "h"), "the parts are of format 0, this merges format 1")


def test_merge_refuses_two_versions_of_a_library():
    from framebench import results

    parts = _parts()
    parts[2] = dict(parts[2], entries=[dict(e, version="9") if e["library"] == "polars" else e for e in parts[2]["entries"]])
    raises(ValueError, lambda: results.merge(parts, sizes(), "h"), "polars reports versions 1.polars and 9")


def test_validate_refuses_documents_that_do_not_hold():
    import copy

    from framebench import results

    good = results.merge(_parts(), sizes(), "h")

    def bad(change, message):
        doc = copy.deepcopy(good)
        change(doc)
        raises(ValueError, lambda: results.validate(doc, sizes(), "h"), "results: " + message)

    raises(ValueError, lambda: results.validate(good, sizes(), "other"), "results: made by harness h, the harness now is other: run the benchmark again (python/bench/README.md)")
    bad(lambda d: d.update(format=2), "format is 2, not 1")
    bad(lambda d: d.update(sizes=[1]), "sizes are [1], not {}".format(sizes()))
    bad(lambda d: d.update(libraries=["pandas"]), "libraries are ['pandas']")
    bad(lambda d: d["tasks"].pop(), "tasks are {}".format([t["id"] for t in good["tasks"][:-1]]))
    bad(lambda d: d["method"].update(runs=3), "warm runs are 3, at least 5 are published")
    bad(lambda d: d["versions"].pop("komira"), "no version of komira")
    bad(lambda d: d["results"].reverse(), "the results are not one per task, size and library in order")
    where = "pandas {} at {} rows".format(good["results"][0]["task"], good["results"][0]["rows"])
    bad(lambda d: d["results"][0].update(status="slow"), "{}: status slow".format(where))
    bad(lambda d: d["results"][0].update(machine=5), "{}: machine 5".format(where))
    bad(lambda d: d["results"][0].update(status="failed"), "{}: failed with no error".format(where))
    bad(lambda d: d["results"][0].update(runs_s=[1.0]), "{}: 1 runs, not 5".format(where))
    bad(lambda d: d["results"][0].update(median_s=1.0), "{}: median_s is not the median of runs_s".format(where))
    bad(lambda d: d["results"][0].update(cold_s=-1), "{}: cold_s is -1".format(where))
    bad(lambda d: d["results"][0].pop("peak_rss_bytes"), "{}: peak_rss_bytes is None".format(where))
    bad(lambda d: d["parts"].pop(), "parts are not one per task and size")
    bad(lambda d: d["results"][0].update(answer_sha256=None), "{}: neither an answer nor why not".format(where))


def test_harness_digest_covers_every_source():
    from framebench import results

    d = scratch()
    os.makedirs(os.path.join(d, "framebench"))
    for name in ("a.py", "b.py", "notes.txt"):
        with open(os.path.join(d, "framebench", name), "w", encoding="utf-8") as f:
            f.write(name)
    main = os.path.join(d, "main.py")
    with open(main, "w", encoding="utf-8") as f:
        f.write("main")
    lib = os.path.join(d, "framebench")
    first = results.harness_digest(lib, main)
    assert results.harness_digest(lib, main) == first
    with open(os.path.join(lib, "notes.txt"), "w", encoding="utf-8") as f:
        f.write("other")
    assert results.harness_digest(lib, main) == first
    with open(os.path.join(lib, "b.py"), "w", encoding="utf-8") as f:
        f.write("changed")
    assert results.harness_digest(lib, main) != first
    with open(os.path.join(lib, "b.py"), "w", encoding="utf-8") as f:
        f.write("b.py")
    with open(main, "w", encoding="utf-8") as f:
        f.write("changed")
    assert results.harness_digest(lib, main) != first
    shutil.rmtree(d)


def test_the_committed_results_are_of_this_harness():
    from framebench import results

    with open(OPTS["results"], encoding="utf-8") as f:
        doc = json.load(f)
    results.validate(doc, sizes(), results.harness_digest(OPTS["lib"], OPTS["main"]))


# ---- bench_main ---------------------------------------------------------------


def _main():
    spec = importlib.util.spec_from_file_location("bench_main", OPTS["main"])
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _exits(argv, message):
    err = io.StringIO()
    with contextlib.redirect_stderr(err):
        try:
            _main().main(argv)
        except SystemExit as e:
            assert e.code == 2, e.code
        else:
            raise AssertionError("bench_main {} did not exit".format(argv))
    assert err.getvalue() == "bench_main: " + message + "\n", err.getvalue()


def test_bench_main_refuses_command_lines_it_does_not_take():
    lib = ["--lib", OPTS["lib"]]
    _exits(lib, "no command")
    _exits(lib + ["gen", "part"], "two commands, gen and part")
    _exits(lib + ["gen", "--rows"], "--rows needs a value")
    _exits(["gen"], "--lib is required")
    _exits(lib + ["dance"], "no command dance; the commands are part, merge, child, gen")
    _exits(lib + ["part", "--task", "sort", "--libraries", "pandas,duckdb"], "--libraries names duckdb; the libraries are pandas, polars, komira")
    _exits(lib + ["gen", "--file", "lineitem.csv", "--out", "x", "--report", "y", "--rows", "ten", "--seed", "7"], "--rows ten is not an integer")


def test_bench_main_parses_repeated_flags():
    command, opts = _main().parse(["--site", "s", "--host-lib", "a", "merge", "--host-lib", "b", "--part", "p1", "--part", "p2"])
    assert command == "merge"
    assert opts == {"--host-lib": ["a", "b"], "--part": ["p1", "p2"], "--site": "s"}


def test_bench_main_gen_writes_the_file_and_its_digest():
    from framebench import data

    d = scratch()
    out, report = os.path.join(d, "o.parquet"), os.path.join(d, "r.json")
    _main().main(["--lib", OPTS["lib"], "gen", "--file", "orders.parquet", "--rows", "100", "--seed", "7", "--out", out, "--report", report])
    with open(report, encoding="utf-8") as f:
        got = json.load(f)
    digest, size = data.sha256_file(out)
    assert got == {"bytes": size, "sha256": digest}
    shutil.rmtree(d)


def test_bench_main_merge_writes_the_results_document():
    from framebench import results

    d = scratch()
    argv = ["--lib", OPTS["lib"], "merge", "--sizes", OPTS["sizes"], "--out-json", os.path.join(d, "results.json")]
    for i, p in enumerate(_parts()):
        path = os.path.join(d, "p{}.json".format(i))
        with open(path, "w", encoding="utf-8") as f:
            json.dump(p, f)
        argv += ["--part", path]
    _main().main(argv)
    with open(os.path.join(d, "results.json"), encoding="utf-8") as f:
        doc = json.load(f)
    results.validate(doc, sizes(), results.harness_digest(OPTS["lib"], OPTS["main"]))
    shutil.rmtree(d)


def main(argv):
    OPTS.update(parse(argv))
    for lib in OPTS["host_lib"]:
        ctypes.CDLL(lib, mode=ctypes.RTLD_GLOBAL)
    sys.path.insert(0, os.path.abspath(OPTS["lib"]))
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
