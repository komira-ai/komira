"""The komira frame programs (queries_komira.py, lane_libraries.py) in this
process: the keys the lane has, the scan every program starts from, and what
SQL says about NULL and the empty input, over small Parquet files written
here. That every key answers as DuckDB does over the tiny reference is held
by test_lane_answers.py (`answers_komira_test`).

    <prefix>/bin/python3.13 -I test_lane_komira_queries.py --site <dir> [--host-lib <lib>]...
        --lane-dir <dir> --reference <dir>

Run by wheel_install_run.py (python/bench_lane/BUCK `komira_queries_test`)
with komira and pyarrow installed. The cases:

- test_the_komira_lane_has_a_program_for_exactly_the_corpus_keys
- test_the_scan_reads_only_the_columns_asked_for_each_under_its_new_name
- test_a_decimal_column_is_refused_by_the_frame_by_name
- test_a_year_is_the_calendar_year_of_every_day_including_leap_days_and_year_ends
- test_a_country_code_is_the_first_two_characters_when_the_corpus_lists_them
- test_a_sum_over_no_rows_is_null_as_sql_says_not_zero
- test_a_sum_of_values_that_are_all_null_is_null_a_count_of_rows_is_not
- test_a_correlation_is_null_when_no_row_has_both_values_nan_when_one_side_is_constant
- test_the_two_largest_values_of_a_group_are_two_rows_ties_counted_as_rows_nulls_are_none
- test_a_key_with_no_program_is_refused_no_query
- test_a_refusal_of_the_frame_is_refused_and_a_failure_of_the_run_is_raised
"""

import datetime
import json
import math
import os
import sys
import tempfile


def _lane_dir(argv):
    return os.path.abspath(argv[argv.index("--lane-dir") + 1])


sys.path.insert(0, _lane_dir(sys.argv))

import komira  # noqa: E402
import komira.pl as kpl  # noqa: E402
import pyarrow as pa  # noqa: E402
import pyarrow.parquet as pq  # noqa: E402

import corpus_keys  # noqa: E402
import lane_harness  # noqa: E402
import lane_libraries  # noqa: E402
import queries_komira  # noqa: E402
from lane_arrow import Refusal  # noqa: E402

CONTEXT = {}


class Library:
    """A KomiraLibrary prepared over Parquet files written from `tables`
    ({name: pyarrow.Table}) in a scratch directory."""

    def __init__(self, tables):
        self._scratch = tempfile.TemporaryDirectory(dir=os.getcwd())
        paths = {}
        for name, table in tables.items():
            paths[name] = os.path.join(self._scratch.name, name + ".parquet")
            pq.write_table(table, paths[name])
        self.library = lane_libraries.KomiraLibrary()
        self.library.start(2)
        self.library.prepare(paths, 2, None)

    def rows(self, key):
        return self.library.run(key, "").to_pylist()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.library.close()
        self._scratch.cleanup()


def test_the_komira_lane_has_a_program_for_exactly_the_corpus_keys():
    with open(os.path.join(CONTEXT["reference"], "answers.json"), encoding="utf-8") as f:
        answered = sorted(json.load(f))
    assert sorted(queries_komira.QUERIES) == answered == sorted(corpus_keys.KEYS)


def test_the_scan_reads_only_the_columns_asked_for_each_under_its_new_name():
    lineitem = pa.table(
        {
            "l_returnflag": ["A", "N"],
            "l_quantity": [1.5, 2.5],
            "l_orderkey": pa.array([7, 8], pa.int64()),
            "l_comment": ["x", "y"],
        }
    )
    with tempfile.TemporaryDirectory(dir=os.getcwd()) as scratch:
        path = os.path.join(scratch, "lineitem.parquet")
        pq.write_table(lineitem, path)
        session = komira.Session(threads=2)
        try:
            scan = queries_komira.parquet_scan(session, {"lineitem": path})
            table = scan(
                "lineitem",
                ["l_returnflag", "l_quantity", "l_orderkey"],
                {"l_quantity": "quantity", "l_orderkey": "key"},
            ).collect().to_arrow()
            try:
                scan("orders", ["o_orderkey"])
            except KeyError as e:
                assert e.args == ("the table orders is not registered",), e
            else:
                raise AssertionError("an unregistered table was scanned")
        finally:
            session.close()
    assert table.schema.names == ["l_returnflag", "quantity", "key"]
    assert table.schema.field("quantity").type == pa.float64() and table.schema.field("key").type == pa.int64()
    assert sorted(table.to_pylist(), key=lambda r: r["key"]) == [
        {"l_returnflag": "A", "quantity": 1.5, "key": 7},
        {"l_returnflag": "N", "quantity": 2.5, "key": 8},
    ]


def test_a_decimal_column_is_refused_by_the_frame_by_name():
    paths = lane_harness.table_paths(CONTEXT["reference"], "tpch")
    session = komira.Session(threads=2)
    try:
        scan = queries_komira.parquet_scan(session, {"lineitem": paths["lineitem"]})
        try:
            scan("lineitem", ["l_quantity"]).collect()
        except komira.UnsupportedOperation as e:
            assert str(e) == "cast: a cast from decimal128 to float64 is not supported yet", e
        else:
            raise AssertionError("a decimal column was cast to float64")
    finally:
        session.close()


def test_a_year_is_the_calendar_year_of_every_day_including_leap_days_and_year_ends():
    days = [
        datetime.date(1970, 1, 1),
        datetime.date(1992, 1, 1),
        datetime.date(1992, 2, 29),
        datetime.date(1992, 3, 1),
        datetime.date(1995, 12, 31),
        datetime.date(1996, 1, 1),
        datetime.date(1998, 12, 1),
        datetime.date(1999, 12, 31),
        datetime.date(2000, 2, 29),
        datetime.date(2000, 3, 1),
        datetime.date(2100, 3, 1),
    ]
    with tempfile.TemporaryDirectory(dir=os.getcwd()) as scratch:
        path = os.path.join(scratch, "days.parquet")
        pq.write_table(pa.table({"d": pa.array(days, pa.date32())}), path)
        session = komira.Session(threads=2)
        try:
            frame = queries_komira._with_year(kpl.scan_parquet(path, session=session), "d", "y")
            found = {r["d"]: r["y"] for r in frame.collect().to_arrow().to_pylist()}
        finally:
            session.close()
    assert found == {d: d.year for d in days}


def test_a_country_code_is_the_first_two_characters_when_the_corpus_lists_them():
    phones = ["13-555-0100", "31-1", "23-2", "29-3", "30-4", "18-5", "17-6", "99-7", "1-8", "41-9"]
    with tempfile.TemporaryDirectory(dir=os.getcwd()) as scratch:
        path = os.path.join(scratch, "phones.parquet")
        pq.write_table(pa.table({"p": phones}), path)
        session = komira.Session(threads=2)
        try:
            frame = kpl.scan_parquet(path, session=session).select(
                kpl.col("p"), queries_komira._country_code(kpl.col("p")).alias("code")
            )
            found = {r["p"]: r["code"] for r in frame.collect().to_arrow().to_pylist()}
        finally:
            session.close()
    assert found == {
        "13-555-0100": "13",
        "31-1": "31",
        "23-2": "23",
        "29-3": "29",
        "30-4": "30",
        "18-5": "18",
        "17-6": "17",
        "99-7": None,
        "1-8": None,
        "41-9": None,
    }


def test_a_sum_over_no_rows_is_null_as_sql_says_not_zero():
    lineitem = pa.table(
        {
            "l_extendedprice": [100.0],
            "l_discount": [0.06],
            "l_quantity": [1.0],
            "l_shipdate": pa.array([datetime.date(2100, 1, 1)], pa.date32()),
        }
    )
    with Library({"lineitem": lineitem}) as lib:
        assert lib.rows("tpch/q6") == [{"revenue": None}]


def _x(**columns):
    n = len(columns["id1"])
    base = {
        "id1": ["a"] * n,
        "id2": ["p"] * n,
        "id3": ["u"] * n,
        "id4": pa.array([1] * n, pa.int32()),
        "id5": pa.array([1] * n, pa.int32()),
        "id6": pa.array([1] * n, pa.int32()),
        "v1": pa.array([1] * n, pa.int32()),
        "v2": pa.array([1] * n, pa.int32()),
        "v3": pa.array([1.0] * n, pa.float64()),
    }
    base.update(columns)
    return pa.table(base)


def test_a_sum_of_values_that_are_all_null_is_null_a_count_of_rows_is_not():
    x = _x(
        id1=["a", "a", "b"],
        id2=["p", "p", "q"],
        id3=["u", "u", "w"],
        id4=pa.array([1, 1, 2], pa.int32()),
        id5=pa.array([1, 1, 2], pa.int32()),
        id6=pa.array([1, 1, 2], pa.int32()),
        v1=pa.array([None, None, 2], pa.int32()),
        v2=pa.array([1, 2, 3], pa.int32()),
        v3=pa.array([None, None, 1.5], pa.float64()),
    )
    with Library({"x": x}) as lib:
        q1 = {r["id1"]: r for r in lib.rows("h2o/q1")}
        assert q1["a"] == {"id1": "a", "v1": None}
        assert q1["b"] == {"id1": "b", "v1": 2}
        q10 = {r["id1"]: r for r in lib.rows("h2o/q10")}
        assert q10["a"] == {"id1": "a", "id2": "p", "id3": "u", "id4": 1, "id5": 1, "id6": 1, "v3": None, "count": 2}


def test_a_correlation_is_null_when_no_row_has_both_values_nan_when_one_side_is_constant():
    x = _x(
        id1=["a"] * 6,
        id2=["a", "a", "b", "b", "c", "c"],
        v1=pa.array([None, None, 1, 1, 1, 2], pa.int32()),
        v2=pa.array([1, 2, 1, 2, 1, 2], pa.int32()),
    )
    with Library({"x": x}) as lib:
        r2 = {r["id2"]: r["r2"] for r in lib.rows("h2o/q9")}
    assert r2["a"] is None
    assert math.isnan(r2["b"]), r2
    assert abs(r2["c"] - 1) < 1e-12, r2


def test_the_two_largest_values_of_a_group_are_two_rows_ties_counted_as_rows_nulls_are_none():
    x = _x(
        id1=["a"] * 10,
        id6=pa.array([1, 1, 1, 2, 2, 3, 3, 4, 4, 4], pa.int32()),
        v3=pa.array([5.0, 7.0, 6.0, 4.0, None, None, None, 9.0, 5.0, 5.0], pa.float64()),
    )
    with Library({"x": x}) as lib:
        rows = lib.rows("h2o/q8")
    by_group = {g: sorted(r["largest2_v3"] for r in rows if r["id6"] == g) for g in (1, 2, 3, 4)}
    assert by_group == {1: [6.0, 7.0], 2: [4.0], 3: [], 4: [5.0, 9.0]}


def test_a_key_with_no_program_is_refused_no_query():
    with Library({"x": _x(id1=["a"])}) as lib:
        for key in ("tpch/q99", "nope", "h2o/q11", "tpch/Q1", ""):
            try:
                lib.library.run(key, "")
            except Refusal as e:
                assert e.construct == lane_libraries.NO_QUERY, (key, e.construct)
            else:
                raise AssertionError("{!r} was answered".format(key))


def test_a_refusal_of_the_frame_is_refused_and_a_failure_of_the_run_is_raised():
    def unsupported(scan):
        raise komira.UnsupportedOperation("a verb the frame has not")

    def refused_by_the_engine(scan):
        raise komira.KomiraError("lower: window", status=-3, code="LOWERING_WINDOW_UNSERVED", step="lower")

    def out_of_memory(scan):
        raise komira.MemoryLimitError("execute: out of budget", status=-3, code="MEMORY_BUDGET_EXCEEDED", step="execute")

    with Library({"x": _x(id1=["a"])}) as lib:
        lib.library._queries = {"u": unsupported, "r": refused_by_the_engine, "m": out_of_memory}
        for key, token in (("u", "unsupported_operation"), ("r", "lower.lowering_window_unserved")):
            try:
                lib.library.run(key, "")
            except Refusal as e:
                assert e.construct == token, (key, e.construct)
            else:
                raise AssertionError("{} was not refused".format(key))
        try:
            lib.library.run("m", "")
        except komira.MemoryLimitError as e:
            assert str(e) == "execute: out of budget", e
        else:
            raise AssertionError("a memory failure was refused")


def main(argv):
    CONTEXT.update(lane_harness.parse_args(argv, valued=("--corpus", "--lane-dir", "--reference")))
    names = sorted(n for n in globals() if n.startswith("test_"))
    for name in names:
        globals()[name]()
        print("ok", name)
    print("{} cases pass".format(len(names)))


if __name__ == "__main__":
    main(sys.argv[1:])
