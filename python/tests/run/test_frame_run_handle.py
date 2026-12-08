"""A frame's terminal under a run handle on the real libkomira (ABI 1.12 or
later): the cases of test_sql_run.py, made through `DataFrame.materialize` and
the polars-shaped `LazyFrame.collect` over a Parquet file written here (3000
rows, five labels of 600 rows each):

- the progress readings of collect over a GROUP BY and of materialize over a
  sort are given on the calling thread, only grow, have done at most total,
  and end with done equal to total and more than 0, and the answers are the
  five groups and the 3000 sorted rows;
- a Ctrl-C from inside the progress callback (SIGINT sent to the main thread,
  whose handler raises KeyboardInterrupt) raises KeyboardInterrupt from
  collect and from materialize, and the session answers the next plan with its
  rows, twice in a row;
- an exception the callback raises is raised from the terminal, and the
  session answers after it;
- a plan the engine refuses before it runs (its file removed after the frame
  was read) raises the engine's error and never calls the callback;
- the session closes.

The test is of the `run/` family (python/tests/BUCK).

    test_frame_run_handle.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` (`--runtime-dir`, which
the rule passes, is not read).
"""

import os
import signal
import sys
import tempfile
import threading

import pyarrow as pa
import pyarrow.parquet as pq

import komira
from komira import _native
from komira import pl

MAIN = threading.main_thread().ident

LABELS = ("alpha", "bravo", "charlie", "delta", "echo")
LABEL_ROWS = [{"label": label, "n": 600} for label in LABELS]


def raised(call):
    try:
        call()
    except BaseException as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def check_readings(seen):
    assert seen, "the progress callback was never called"
    for done, total in seen:
        assert 0 <= done <= total, seen
    assert seen == sorted(seen), seen
    assert len(set(seen)) == len(seen), seen
    done, total = seen[-1]
    assert done == total > 0, seen


def write_labels(path):
    """3000 rows of `label`, the five labels in turn, in six row groups."""
    table = pa.table({"label": [LABELS[i % 5] for i in range(3000)]})
    pq.write_table(table, path, row_group_size=500)


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    native = _native.load(os.path.join(lib_dir, "libkomira"))
    assert native.has("komira_plan_stream_run"), komira.abi_version()
    signal.signal(signal.SIGINT, signal.default_int_handler)

    with tempfile.TemporaryDirectory() as work, komira.Session() as s:
        path = os.path.join(work, "labels.parquet")
        write_labels(path)
        groups = pl.scan_parquet(path, session=s).group_by("label").agg(pl.len().alias("n")).sort("label")
        rows = komira.read_parquet(path, session=s).sort_values("label")

        def collect_groups(**kwargs):
            return groups.collect(**kwargs).to_arrow().to_pylist()

        def sorted_labels(**kwargs):
            return rows.materialize(**kwargs).to_arrow().column("label").to_pylist()

        want_sorted = sorted(LABELS[i % 5] for i in range(3000))
        for name, run, want in (("collect", collect_groups, LABEL_ROWS), ("materialize", sorted_labels, want_sorted)):
            seen, threads = [], set()

            def record(done, total):
                seen.append((done, total))
                threads.add(threading.get_ident())

            assert run(progress=record) == want, name
            check_readings(seen)
            assert threads == {MAIN}, (name, threads)

            # Ctrl-C from inside the callback: the handler raises in this thread.
            for _ in range(2):
                e = raised(lambda: run(progress=lambda done, total: signal.pthread_kill(MAIN, signal.SIGINT)))
                assert type(e) is KeyboardInterrupt, (name, repr(e))
                assert run() == want, name

            stop = ValueError("stop")

            def fail(done, total):
                raise stop

            assert raised(lambda: run(progress=fail)) is stop, name
            assert run() == want, name

        # A plan refused before it is checked counts no segment.
        gone = os.path.join(work, "gone.parquet")
        write_labels(gone)
        frame = komira.read_parquet(gone, session=s)
        os.remove(gone)
        seen = []
        e = raised(lambda: frame.materialize(progress=lambda done, total: seen.append((done, total))))
        assert isinstance(e, komira.KomiraError) and e.status == -3, repr(e)
        assert seen == [], seen
        assert collect_groups() == LABEL_ROWS
    assert s.closed
    print("frame_run_handle: libkomira {} reports a frame's progress and answers after Ctrl-C".format(komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
