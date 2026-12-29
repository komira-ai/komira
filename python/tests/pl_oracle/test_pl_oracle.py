"""komira.pl's edges on the real libkomira, beside its oracle: the programs
held to polars itself, one test per capability, are the polars cells of the
surface capability matrix (src/tests/e2e/polars_e2e).

What no polars answer can check: head on an unordered frame is some n rows of
the frame; the default session is one session; collect() twice runs the plan
twice; collect() calls the plan entry and never the SQL entry; explain()
renders the plan; a missing file is refused at the reader with the engine's
message; frames of two sessions are refused by concat; an Arrow IPC stream, a
Parquet file, a missing file and a decimal column are refused by `scan_ipc` at
the reader with the engine's message; and the min of a string column, which
the engine's aggregation sinks do not serve yet, is refused at the terminal at
execute.

The file the edges read is a Parquet file pyarrow writes here, with nulls in
every column but the key.

The test is of the `pl_oracle/` family (python/tests/BUCK): CPython 3.13
alone, the one minor with a pinned polars (1.44.2), on the real libkomira, with
the generated plan modules, protobuf, polars and pyarrow.

    test_pl_oracle.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import argparse
import os
import sys
import tempfile

import pyarrow as pa
import pyarrow.feather as feather
import pyarrow.parquet as pq

import komira.pl as kpl
from komira import KomiraError, Session, UnsupportedOperation
from komira import _native


def raised(call):
    try:
        call()
    except BaseException as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


# ---- the file ------------------------------------------------------------------

COLUMNS = {
    "id": (pa.int64(), [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]),
    "g": (pa.string(), ["a", "b", "a", None, "c", "b", "a", "c", None, "b"]),
    "x": (pa.int64(), [5, -3, None, 7, 0, -8, 2, None, 9, 4]),
    "y": (pa.float64(), [1.5, None, -2.25, 4.0, 0.5, None, 3.75, -1.0, 2.0, 0.0]),
    "flag": (pa.bool_(), [True, False, None, True, True, False, None, False, True, True]),
    "s": (pa.string(), ["Apple", "banana", "Cherry", None, "date", "Elder", "fig", "grape", None, "apple pie"]),
    "i32": (pa.int32(), [1, 2, None, -4, 5, 6, 7, None, 9, 10]),
    "f32": (pa.float32(), [0.5, 1.5, None, -2.0, 4.0, None, 0.25, 8.0, 1.0, -0.5]),
    "u16": (pa.uint16(), [1, 2, 3, None, 65535, 6, 7, 8, None, 10]),
}


def table():
    return pa.table({name: pa.array(values, type=t) for name, (t, values) in COLUMNS.items()})


# ---- the edges ---------------------------------------------------------------


def test_head_of_an_unordered_frame_is_some_rows_of_it(session, path):
    got = kpl.scan_parquet(path, session=session).head(3).collect().to_arrow()
    assert got.num_rows == 3
    rows = table().to_pylist()
    for row in got.to_pylist():
        assert row in rows, row


def test_ipc_scan_refusals(session, work):
    """A stream, a Parquet file, a missing file and a decimal column are refused at
    the reader, each with the engine's message naming the file."""
    not_a_file = (
        "arrow ipc: '{}' is not an Arrow IPC file (it does not start and end with ARROW1); "
        "an Arrow IPC stream is not read"
    )
    stream = os.path.join(work, "stream.arrow")
    with pa.OSFile(stream, "wb") as sink, pa.ipc.new_stream(sink, table().schema) as writer:
        writer.write_table(table())
    parquet = os.path.join(work, "t.parquet")
    pq.write_table(table(), parquet)
    for path in (stream, parquet):
        e = raised(lambda: kpl.scan_ipc(path, session=session))
        assert isinstance(e, KomiraError) and e.step == "bind" and str(e) == not_a_file.format(path), repr(e)
    missing = os.path.join(work, "missing.arrow")
    e = raised(lambda: kpl.scan_ipc(missing, session=session))
    assert isinstance(e, KomiraError) and e.step == "bind", repr(e)
    assert str(e).startswith("arrow ipc: '{}' cannot be opened: ".format(missing)), repr(e)
    decimals = os.path.join(work, "decimals.arrow")
    feather.write_feather(pa.table({"d": pa.array([1, 2], pa.decimal128(10, 2))}), decimals)
    e = raised(lambda: kpl.scan_ipc(decimals, session=session))
    want = "arrow ipc: '{}' has column 'd' of type decimal128, which komira does not read".format(decimals)
    assert isinstance(e, KomiraError) and e.step == "bind" and str(e) == want, repr(e)
    # The session answers after each refusal.
    good = os.path.join(work, "t.arrow")
    feather.write_feather(table(), good)
    assert kpl.scan_ipc(good, session=session).select(kpl.len()).collect().to_arrow().to_pylist() == [{"len": 10}]


def test_default_session(path):
    got = kpl.scan_parquet(path).select(kpl.len()).collect().to_arrow()
    assert got.to_pylist() == [{"len": 10}]
    assert kpl.scan_parquet(path)._session is kpl.scan_parquet(path)._session


def test_collect_twice_runs_twice(session, path):
    lf = kpl.scan_parquet(path, session=session).filter(kpl.col("x") > 0).select("id")
    first = lf.collect()
    second = lf.collect()
    assert first is not second
    assert sorted(first.to_arrow()["id"].to_pylist()) == [0, 3, 6, 8, 9]
    assert sorted(second.to_arrow()["id"].to_pylist()) == [0, 3, 6, 8, 9]


class Spy:
    """The library's calls, recording the name of each one made."""

    def __init__(self, native):
        self.native = native
        self.calls = []

    def __getattr__(self, name):
        self.calls.append(name)
        return getattr(self.native, name)


def test_collect_calls_the_plan_entry_and_never_sql(path):
    s = Session()
    spy = Spy(s._native)
    s._native = spy
    lf = kpl.scan_parquet(path, session=s).filter(kpl.col("x") > 0).sort("id").head(2)
    lf.explain()
    got = lf.collect().to_arrow()
    assert got["id"].to_pylist() == [0, 3]
    assert "sql_stream" not in spy.calls, spy.calls
    assert spy.calls == [
        "parquet_schema",
        "plan_render",
        "has",
        "_fn",
        "run_new",
        "plan_stream_run",
        "run_progress",
        "run_free",
    ], spy.calls
    s.close()


def test_explain_renders_the_plan(session, path):
    text = kpl.scan_parquet(path, session=session).filter(kpl.col("x") > 0).select("id").explain()
    assert isinstance(text, str) and text, text
    assert "SELECT" not in text, text


def test_missing_file_is_refused_at_the_reader(session, work):
    missing = os.path.join(work, "missing.parquet")
    e = raised(lambda: kpl.scan_parquet(missing, session=session))
    assert isinstance(e, KomiraError), repr(e)
    assert missing in str(e), str(e)


def test_two_sessions_never_meet(session, path):
    other = Session()
    a = kpl.scan_parquet(path, session=session)
    b = kpl.scan_parquet(path, session=other)
    e = raised(lambda: kpl.concat([a, b]))
    assert type(e) is UnsupportedOperation, repr(e)
    assert str(e) == "concat: frame 1 runs on another session than frame 0; frames of two sessions never meet"
    other.close()


def test_statistics_the_engine_does_not_serve_are_refused_at_the_terminal(session, path):
    """The min of a string column builds the plan's own aggregate (the
    engine's to refuse, rules section 6); the engine's aggregation sinks do
    not serve it yet, so collect() raises its refusal at execute. (median, std
    and var run: the polars cells of src/tests/e2e/polars_e2e hold them to
    polars.)"""
    lf = kpl.scan_parquet(path, session=session)
    for expr in (kpl.col("s").min(),):
        frame = lf.select(expr)
        e = raised(frame.collect)
        assert isinstance(e, KomiraError), repr(e)
        assert e.step == "execute", (e.step, e.code, str(e))


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--lib-dir", required=True)
    parser.add_argument("--runtime-dir", required=True)
    args = parser.parse_args(argv)
    lib_dir = os.path.join(args.lib_dir, "libkomira")
    _native.load(lib_dir)
    with tempfile.TemporaryDirectory() as work:
        path = os.path.join(work, "t.parquet")
        pq.write_table(table(), path)
        with Session() as session:
            test_head_of_an_unordered_frame_is_some_rows_of_it(session, path)
            test_ipc_scan_refusals(session, work)
            test_default_session(path)
            test_collect_twice_runs_twice(session, path)
            test_collect_calls_the_plan_entry_and_never_sql(path)
            test_explain_renders_the_plan(session, path)
            test_missing_file_is_refused_at_the_reader(session, work)
            test_two_sessions_never_meet(session, path)
            test_statistics_the_engine_does_not_serve_are_refused_at_the_terminal(session, path)
    print("pl_oracle: the edge cases passed")


if __name__ == "__main__":
    main(sys.argv[1:])
