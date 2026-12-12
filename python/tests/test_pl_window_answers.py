"""komira.pl's window verbs over timestamps and its rank methods, each program
held to the committed DuckDB answer of its case (window_answers/README.md) and
to polars' own answer to the same program over the same file.

The cases: shift and diff of timestamps (a Duration of the column's unit), the
same per user, cum_sum per user, session numbers from a gap over a timedelta,
the lag-filter-lead pattern, a file with no row, and rank with method "min",
"max", "average", "dense" and "ordinal". polars has no pct and no way to put
nulls first or last in a rank, so the pct columns and the cases rank_top,
rank_bottom and rank_by_group_desc_bottom belong to the pandas-shaped frame's
test only; a rank here is held on the columns rmin, rmax, ravg, rdense and
rfirst of the na_option "keep" cases (a null ranks null in polars). A filter
on a sum per user, which reads the sum through a 0/1 column, is held to the
rows polars keeps and to the ids the sums give.

polars' over() makes a null key a group of its own, where the committed
answers (written for the pandas-shaped frame) are null on a row whose key is
null. So each answer is held to the committed one on the rows whose key is not
null, and komira.pl's answer is held to polars' on every row, null keys
included.

polars 1.44's `over(order_by=..., nulls_last=True)` puts a null order key
first all the same, where its `nulls_last` and DuckDB's NULLS LAST put it
last; komira.pl puts it last. So in the order_by spelling, polars' answer is
not held on the rows of a partition whose order key (`ts`) is null; komira.pl's
is held to the committed answer there too.

Every value is compared exactly: a timestamp as its ticks since the epoch (a
tms column in milliseconds, the others in microseconds), a Duration as its
ticks, a rank by value (komira's rank is an Int64 where polars gives a UInt32).

    test_pl_window_answers.py --lib-dir <dir> --runtime-dir <dir>

`<dir>` holds `libkomira`, the four tables the oracle wrote (`events.parquet`,
`empty_events.parquet`, `sales.parquet`, `empty_sales.parquet`) and
`expected/<case>.tsv`.
"""

import argparse
import datetime
import importlib
import operator
import os
import sys

import pyarrow as pa
import pyarrow.parquet as pq

import komira.pl as kpl
from komira import Session, UnsupportedOperation, _native

EPOCH = datetime.datetime.fromtimestamp(0, datetime.timezone.utc).replace(tzinfo=None)
TICKS = {
    "us": datetime.timedelta(microseconds=1),
    "ms": datetime.timedelta(milliseconds=1),
}

# A spelling of the order a per-user window reads rows in: the frame sorted by
# (user_id, ts, id), or the frame as it is with the order given to over().
SORTED = "sorted"
ORDER_BY = "order_by"
SPELLINGS = (SORTED, ORDER_BY)


class Env:
    """The library's directory, a komira session and the real polars."""

    def __init__(self, lib_dir, session, polars):
        self.lib_dir = lib_dir
        self.session = session
        self.polars = polars

    def table(self, name):
        return os.path.join(self.lib_dir, name + ".parquet")

    def scan(self, pl, name):
        if pl is kpl:
            return kpl.scan_parquet(self.table(name), session=self.session)
        return pl.scan_parquet(self.table(name))


# ---- the committed answers and the comparison ----------------------------------


def read_expected(env, case):
    """The committed answer of `case`: its columns and, by id, each row as a
    dict (an empty cell is None)."""
    with open(os.path.join(env.lib_dir, "expected", case + ".tsv"), encoding="utf-8") as f:
        lines = f.read().split("\n")
    assert lines[-1] == "", case
    header = lines[0].split("\t")
    rows = {}
    for line in lines[1:-1]:
        cells = line.split("\t")
        row = {}
        for name, cell in zip(header, cells):
            row[name] = None if cell == "" else number(cell)
        rows[row["id"]] = row
    return header, rows


def number(cell):
    try:
        return int(cell)
    except ValueError:
        return float(cell)


def ticks(value, unit):
    """A timestamp as its ticks since the epoch, a duration as its ticks, any
    other value as it is."""
    if isinstance(value, datetime.datetime):
        return (value - EPOCH) // TICKS[unit]
    if isinstance(value, datetime.timedelta):
        return value // TICKS[unit]
    return value


def by_id(table, columns):
    """`table`'s rows as {id: {column: value}}, the columns' values as ticks."""
    out = {}
    for row in table.to_pylist():
        assert row["id"] not in out, row["id"]
        out[row["id"]] = {name: ticks(row[name], unit) for name, unit in columns}
    return out


def null_key_ids(env, name, key):
    """The ids of the rows of the table `name` whose `key` is null."""
    t = pq.read_table(env.table(name), columns=["id", key]).to_pylist()
    return {r["id"] for r in t if r[key] is None}


def null_order_partition_ids(env, name, key, order):
    """The ids of the rows of the table `name` in a partition of `key` (not
    null) that holds a row whose `order` is null."""
    t = pq.read_table(env.table(name), columns=["id", key, order]).to_pylist()
    holders = {r[key] for r in t if r[key] is not None and r[order] is None}
    return {r["id"] for r in t if r[key] in holders}


def hold_to_answer(env, case, table, columns, skip=frozenset(), label=None):
    """Every row of the committed answer of `case` is in `table` and nowhere
    else, and each of `columns` ((name, unit) pairs) equals the committed
    value, on the rows whose id is not in `skip`. A failure names `label`
    (the case, the spelling and who answered), or the case."""
    label = label or case
    header, expected = read_expected(env, case)
    got = by_id(table, columns)
    assert sorted(got) == sorted(expected), (label, sorted(got), sorted(expected))
    for name, _ in columns:
        assert name in header, (label, name, header)
    for id_, row in expected.items():
        if id_ in skip:
            continue
        for name, _ in columns:
            assert got[id_][name] == row[name], (label, id_, name, got[id_][name], row[name])


def hold_equal(case, komira_table, polars_table, columns, skip=frozenset()):
    """komira.pl's answer equals polars' on every row and column, but the
    rows whose id is in `skip`."""
    ours = {i: row for i, row in by_id(komira_table, columns).items() if i not in skip}
    theirs = {i: row for i, row in by_id(polars_table, columns).items() if i not in skip}
    assert ours == theirs, (case, ours, theirs)


def hold(env, case, program, columns, spelling=None, table="events", key="user_id"):
    """Runs `program` with komira.pl and with polars over the table and holds
    both to the committed answer of `case` (skipping the rows whose `key` is
    null) and komira.pl's to polars'. Returns komira.pl's answer."""
    answers = []
    for pl in (kpl, env.polars):
        answers.append(program(env, pl, spelling).collect().to_arrow())
    skip = null_key_ids(env, table, key) if key else frozenset()
    label = case if spelling is None else "{} ({})".format(case, spelling)
    # polars' over(order_by=...) puts a null `ts` first (the module docstring).
    unlike = frozenset()
    if spelling == ORDER_BY and table == "events":
        unlike = frozenset(null_order_partition_ids(env, table, "user_id", "ts"))
    hold_to_answer(env, case, answers[0], columns, skip, "{} by komira.pl".format(label))
    hold_to_answer(env, case, answers[1], columns, skip | unlike, "{} by polars".format(label))
    hold_equal(label, answers[0], answers[1], columns, unlike)
    return answers[0]


def types_of(table):
    return {f.name: f.type for f in table.schema}


def refused(run):
    """The UnsupportedOperation `run()` raises; fails when it raises none."""
    try:
        run()
    except UnsupportedOperation as e:
        assert str(e), "an UnsupportedOperation with no message"
        return e
    raise AssertionError("not refused")


# ---- the programs ----------------------------------------------------------------


def events(env, pl, spelling):
    """The events table, sorted by (user_id, ts, id) with nulls last for the
    sorted spelling."""
    lf = env.scan(pl, "events")
    if spelling == SORTED:
        return lf.sort("user_id", "ts", "id", nulls_last=True)
    return lf


def per_user(expr, spelling):
    """`expr` per user, in the timestamp order the spelling gives."""
    if spelling == SORTED:
        return expr.over("user_id")
    return expr.over("user_id", order_by=["ts", "id"], nulls_last=True)


def shift_ts(env, pl, spelling):
    c = pl.col
    return events(env, pl, SORTED).select(
        "id",
        c("ts").shift(1).alias("prev"),
        c("ts").shift(-2).alias("next2"),
        c("tms").shift(1).alias("prev_ms"),
    )


def shift_ts_by_user(env, pl, spelling):
    c = pl.col
    return events(env, pl, spelling).select(
        "id",
        per_user(c("ts").shift(1), spelling).alias("prev"),
        per_user(c("ts").shift(-1), spelling).alias("next"),
    )


def shift_int_by_user(env, pl, spelling):
    c = pl.col
    return events(env, pl, spelling).select(
        "id",
        per_user(c("x").shift(1), spelling).alias("prev_x"),
        per_user(c("x").shift(-1), spelling).alias("next_x"),
    )


def diff_ts(env, pl, spelling):
    c = pl.col
    return events(env, pl, SORTED).select(
        "id",
        c("ts").diff(1).alias("gap"),
        c("ts").diff(-1).alias("back"),
        c("tms").diff().alias("gap_ms"),
    )


def diff_ts_by_user(env, pl, spelling):
    c = pl.col
    return events(env, pl, spelling).select(
        "id",
        per_user(c("ts").diff(1), spelling).alias("gap"),
        per_user(c("ts").diff(2), spelling).alias("gap2"),
    )


def cumsum_by_user(env, pl, spelling):
    c = pl.col
    return events(env, pl, spelling).select(
        "id",
        per_user(c("x").cum_sum(), spelling).alias("running"),
    )


def flagged(env, pl, spelling):
    """The events with the gap to the user's previous event and `is_new`, 1
    where the event has no user, no previous event or a gap over 30 minutes."""
    c = pl.col
    half_hour = datetime.timedelta(minutes=30)
    with_gap = events(env, pl, spelling).with_columns(per_user(c("ts").diff(), spelling).alias("gap"))
    new = (c("user_id").is_null() | c("gap").is_null()) | (c("gap") > half_hour)
    return with_gap.with_columns(pl.when(new).then(1).otherwise(0).alias("is_new"))


def sessions(env, pl, spelling):
    c = pl.col
    return flagged(env, pl, spelling).select(
        "id",
        "gap",
        "is_new",
        per_user(c("is_new").cum_sum(), spelling).alias("session_no"),
    )


def next_kept_start(env, pl, spelling):
    c = pl.col
    kept = flagged(env, pl, spelling).filter(c("is_new") == 1)
    return kept.select("id", per_user(c("ts").shift(-1), spelling).alias("next_start"))


def empty_events(env, pl, spelling):
    c = pl.col
    lf = env.scan(pl, "empty_events").sort("user_id", "ts", "id", nulls_last=True)
    return lf.select(
        "id",
        c("ts").shift(1).over("user_id").alias("prev"),
        c("ts").diff().over("user_id").alias("gap"),
        c("x").cum_sum().over("user_id").alias("running"),
    )


RANKS = (("rmin", "min"), ("rmax", "max"), ("ravg", "average"), ("rdense", "dense"), ("rfirst", "ordinal"))
RANK_COLUMNS = [(name, None) for name, _ in RANKS]


def ranks(table, descending, grouped, spelling=SORTED):
    """The five ranks of `v` of `table`, of the whole column or per `g`; the
    frame sorted by id (the tie-break of "ordinal"), or as it is with
    over(order_by="id")."""

    def program(env, pl, spelling_):
        lf = env.scan(pl, table)
        if spelling == SORTED:
            lf = lf.sort("id")
        out = []
        for name, method in RANKS:
            expr = pl.col("v").rank(method, descending=descending)
            if grouped:
                expr = expr.over("g") if spelling == SORTED else expr.over("g", order_by="id")
            out.append(expr.alias(name))
        return lf.select("id", *out)

    return program


# ---- the tests ---------------------------------------------------------------------


def test_shift_of_timestamps_keeps_the_type_and_the_answer(env):
    ts = [("prev", "us"), ("next2", "us"), ("prev_ms", "ms")]
    got = hold(env, "shift_ts", shift_ts, ts, key=None)
    assert types_of(got) == {
        "id": pa.int64(),
        "prev": pa.timestamp("us"),
        "next2": pa.timestamp("us"),
        "prev_ms": pa.timestamp("ms"),
    }, types_of(got)


def test_shift_of_timestamps_per_user_equals_the_answer(env):
    for spelling in SPELLINGS:
        got = hold(env, "shift_ts_by_user", shift_ts_by_user, [("prev", "us"), ("next", "us")], spelling)
        assert types_of(got)["prev"] == pa.timestamp("us"), spelling


def test_shift_of_integers_per_user_equals_the_answer(env):
    for spelling in SPELLINGS:
        hold(env, "shift_int_by_user", shift_int_by_user, [("prev_x", None), ("next_x", None)], spelling)


def test_diff_of_timestamps_is_a_duration_of_the_columns_unit(env):
    columns = [("gap", "us"), ("back", "us"), ("gap_ms", "ms")]
    got = hold(env, "diff_ts", diff_ts, columns, key=None)
    assert types_of(got) == {
        "id": pa.int64(),
        "gap": pa.duration("us"),
        "back": pa.duration("us"),
        "gap_ms": pa.duration("ms"),
    }, types_of(got)


def test_diff_of_timestamps_per_user_equals_the_answer(env):
    for spelling in SPELLINGS:
        got = hold(env, "diff_ts_by_user", diff_ts_by_user, [("gap", "us"), ("gap2", "us")], spelling)
        assert types_of(got)["gap2"] == pa.duration("us"), spelling


def test_cum_sum_per_user_in_timestamp_order_equals_the_answer(env):
    for spelling in SPELLINGS:
        hold(env, "cumsum_by_user", cumsum_by_user, [("running", None)], spelling)


def test_session_numbers_from_a_gap_over_a_timedelta_equal_the_answer(env):
    columns = [("gap", "us"), ("is_new", None), ("session_no", None)]
    for spelling in SPELLINGS:
        hold(env, "sessions", sessions, columns, spelling)


def test_lag_then_filter_then_lead_gives_the_next_session_start(env):
    for spelling in SPELLINGS:
        got = hold(env, "next_kept_start", next_kept_start, [("next_start", "us")], spelling)
        assert types_of(got)["next_start"] == pa.timestamp("us"), spelling


def test_shift_diff_and_cum_sum_of_a_file_with_no_row_are_empty_and_typed(env):
    got = hold(env, "empty_events", empty_events, [("prev", "us"), ("gap", "us"), ("running", None)], key=None)
    assert got.num_rows == 0
    assert types_of(got)["prev"] == pa.timestamp("us")
    assert types_of(got)["gap"] == pa.duration("us")


def test_rank_of_a_column_with_ties_and_nulls_equals_the_answer(env):
    got = hold(env, "rank_keep", ranks("sales", False, False), RANK_COLUMNS, key=None)
    assert types_of(got)["ravg"] == pa.float64()
    for name in ("rmin", "rmax", "rdense", "rfirst"):
        assert types_of(got)[name] == pa.int64(), name


def test_descending_rank_equals_the_answer(env):
    hold(env, "rank_desc", ranks("sales", True, False), RANK_COLUMNS, key=None)


def test_rank_per_group_equals_the_answer(env):
    for spelling in SPELLINGS:
        hold(env, "rank_by_group", ranks("sales", False, True, spelling), RANK_COLUMNS, table="sales", key="g")


def test_rank_of_a_file_with_no_row_is_empty(env):
    got = hold(env, "rank_empty", ranks("empty_sales", False, True), RANK_COLUMNS, key=None)
    assert got.num_rows == 0


def test_timestamp_minus_timestamp_is_a_duration_of_the_columns_unit(env):
    def program(env, pl, spelling):
        c = pl.col
        lf = events(env, pl, SORTED).with_columns(
            c("ts").shift(1).alias("before"), c("tms").shift(1).alias("before_ms")
        )
        return lf.select(
            "id",
            (c("ts") - c("before")).alias("gap"),
            (c("tms") - c("before_ms")).alias("gap_ms"),
        )

    got = hold(env, "diff_ts", program, [("gap", "us"), ("gap_ms", "ms")], key=None)
    assert types_of(got)["gap"] == pa.duration("us")
    assert types_of(got)["gap_ms"] == pa.duration("ms")


def test_timestamps_of_different_units_cannot_be_subtracted(env):
    lf = events(env, kpl, SORTED)
    refused(lambda: lf.select((kpl.col("ts") - kpl.col("tms")).alias("d")).collect())
    refused(lambda: lf.select((kpl.col("tms") - kpl.col("ts")).alias("d")).collect())


def test_duration_compares_with_a_timedelta_on_either_side(env):
    """Each operator, the timedelta on the right and on the left, over a
    Duration of microseconds and one of milliseconds: the ids kept are the
    rows of the committed gaps (diff_ts) that satisfy it, polars' and
    komira.pl's alike."""
    _, expected = read_expected(env, "diff_ts")
    limits = {
        "gap": (datetime.timedelta(minutes=15), 900000000),
        "gap_ms": (datetime.timedelta(minutes=15), 900000),
    }
    ops = (operator.lt, operator.le, operator.gt, operator.ge, operator.eq, operator.ne)
    for name, (limit, count) in limits.items():
        for op in ops:
            want = sorted(i for i, r in expected.items() if r[name] is not None and op(r[name], count))
            assert 0 < len(want) < len(expected), (name, op, want)
            for pl in (kpl, env.polars):
                for flip in (False, True):

                    def program(pl=pl, op=op, flip=flip, name=name, limit=limit):
                        base = diff_ts(env, pl, None).select("id", pl.col(name))
                        # `limit OP column` reads as the column's flipped operator
                        cond = op(limit, pl.col(name)) if flip else op(pl.col(name), limit)
                        return base.filter(cond).select("id")

                    got = sorted(program().collect().to_arrow().column("id").to_pylist())
                    expected_ids = want
                    if flip:
                        flipped = {
                            operator.lt: operator.gt,
                            operator.le: operator.ge,
                            operator.gt: operator.lt,
                            operator.ge: operator.le,
                            operator.eq: operator.eq,
                            operator.ne: operator.ne,
                        }[op]
                        expected_ids = sorted(
                            i for i, r in expected.items() if r[name] is not None and flipped(r[name], count)
                        )
                    assert got == expected_ids, (name, op.__name__, flip, got, expected_ids)


def test_timedelta_that_is_not_a_whole_number_of_ticks_is_refused(env):
    lf = diff_ts(env, kpl, None)
    refused(lambda: lf.filter(kpl.col("gap_ms") > datetime.timedelta(microseconds=1500)).collect())
    refused(lambda: lf.filter(datetime.timedelta(microseconds=1500) == kpl.col("gap_ms")).collect())


def test_a_filter_on_a_sum_per_user_keeps_the_rows_polars_keeps(env):
    # A broadcast sum is a CASE (0 where its window has no value), which the
    # engine's filter takes only as a 0/1 column. The sums of x per user are
    # 15, 21, 9, 21 and 29, and 25 for the null key, which polars' over()
    # makes a group of its own.
    def kept(pl):
        lf = env.scan(pl, "events").filter(pl.col("x").sum().over("user_id") > 20)
        return sorted(lf.select("id").collect().to_arrow().column("id").to_pylist())

    ours = kept(kpl)
    assert ours == [7, 8, 9, 11, 12, 13, 14, 15, 16, 17], ours
    assert ours == kept(env.polars), (ours, kept(env.polars))


def test_ordinal_rank_without_an_order_is_refused_naming_the_method(env):
    lf = env.scan(kpl, "sales")
    e = refused(lambda: lf.select(kpl.col("v").rank("ordinal")).collect())
    assert "ordinal" in str(e), str(e)
    e = refused(lambda: lf.select(kpl.col("v").rank("ordinal").over("g")).collect())
    assert "ordinal" in str(e), str(e)


TESTS = [
    test_a_filter_on_a_sum_per_user_keeps_the_rows_polars_keeps,
    test_cum_sum_per_user_in_timestamp_order_equals_the_answer,
    test_descending_rank_equals_the_answer,
    test_diff_of_timestamps_is_a_duration_of_the_columns_unit,
    test_diff_of_timestamps_per_user_equals_the_answer,
    test_duration_compares_with_a_timedelta_on_either_side,
    test_lag_then_filter_then_lead_gives_the_next_session_start,
    test_ordinal_rank_without_an_order_is_refused_naming_the_method,
    test_rank_of_a_column_with_ties_and_nulls_equals_the_answer,
    test_rank_of_a_file_with_no_row_is_empty,
    test_rank_per_group_equals_the_answer,
    test_session_numbers_from_a_gap_over_a_timedelta_equal_the_answer,
    test_shift_diff_and_cum_sum_of_a_file_with_no_row_are_empty_and_typed,
    test_shift_of_integers_per_user_equals_the_answer,
    test_shift_of_timestamps_keeps_the_type_and_the_answer,
    test_shift_of_timestamps_per_user_equals_the_answer,
    test_timedelta_that_is_not_a_whole_number_of_ticks_is_refused,
    test_timestamp_minus_timestamp_is_a_duration_of_the_columns_unit,
    test_timestamps_of_different_units_cannot_be_subtracted,
]


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--lib-dir", required=True)
    parser.add_argument("--runtime-dir", required=True)
    args = parser.parse_args(argv)
    lib_dir = os.path.abspath(args.lib_dir)
    # The library is loaded before polars is imported.
    _native.load(os.path.join(lib_dir, "libkomira"))
    polars = importlib.import_module("polars")
    with Session() as session:
        env = Env(lib_dir, session, polars)
        for test in TESTS:
            test(env)
    print("pl_window_answers: {} tests passed".format(len(TESTS)))


if __name__ == "__main__":
    main(sys.argv[1:])
