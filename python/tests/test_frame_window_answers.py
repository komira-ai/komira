"""The pandas-shaped frame's lag, lead and rank over timestamps and ties, held
to the committed DuckDB answers and to pandas' own answers
(`frame_window_answers_test`, CPython 3.13, the real libkomira).

The data is what the `window_answers` oracle wrote (`window_answers/README.md`):
`events.parquet`, `sales.parquet` and an empty file of each, and the committed
answers `expected/<case>.tsv`, one per case, rows in id order, a timestamp as
its microseconds since the epoch (milliseconds for the column `tms`), a
difference of two as microseconds (milliseconds for `tms`), an empty cell a
NULL. Each case below is the pandas program that its SQL in
`window_answers/cases.sql` stands for, written once against the pandas API:

- run on a komira frame (`komira.read_parquet`), its materialized Arrow
  answer, row by row in id order, equals the committed answer; a timestamp or
  duration column has the unit of the column it came from, an integer column
  an integer type and a rank a float64;
- run on the pandas DataFrame of the same file (`pandas.read_parquet`), the
  committed answer equals pandas' own answer (NaN and NaT are NULL), so the
  SQL means what pandas does;
- every `expected/*.tsv` is read by exactly one case, and the cases are those
  files, so a case cannot be dropped without the test saying so.

Comparisons with a `datetime.timedelta`, `notna` of a duration and the
refusals that need a frame read from a file follow. Floats are compared by
value, exactly.

    test_frame_window_answers.py --lib-dir <dir> [--runtime-dir <dir>]

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`; the tables are at
`<dir>/<name>.parquet` and the answers at `<dir>/expected/<case>.tsv`.
"""

import collections
import datetime
import os
import sys

import komira
from komira import _native

# A column of an answer: its name and its kind. "int" and "float" are numbers;
# "us" and "ms" are a timestamp or a duration counted in microseconds or in
# milliseconds since the epoch or between two.
Column = collections.namedtuple("Column", "name kind")
Case = collections.namedtuple("Case", "name table program columns")

THIRTY_MINUTES = datetime.timedelta(minutes=30)

METHODS = ("min", "max", "average", "first", "dense")
RANK_NAMES = {
    "min": ("rmin", "pmin"),
    "max": ("rmax", "pmax"),
    "average": ("ravg", "pavg"),
    "first": ("rfirst", "pfirst"),
    "dense": ("rdense", "pdense"),
}
RANK_COLUMNS = [Column("id", "int")] + [
    Column(RANK_NAMES[m][i], "float") for i in (0, 1) for m in METHODS
]


# ---- the programs -----------------------------------------------------------
# Each takes the frame of its table, komira's or pandas', and returns a frame
# with the answer's columns.


def by_user_and_time(df):
    return df.sort_values(["user_id", "ts", "id"])


def shift_ts(df):
    df = by_user_and_time(df)
    out = df.assign(prev=df["ts"].shift(), next2=df["ts"].shift(-2), prev_ms=df["tms"].shift())
    return out[["id", "prev", "next2", "prev_ms"]]


def diff_ts(df):
    df = by_user_and_time(df)
    out = df.assign(gap=df["ts"].diff(), back=df["ts"].diff(-1), gap_ms=df["tms"].diff())
    return out[["id", "gap", "back", "gap_ms"]]


def shift_ts_by_user(df):
    df = by_user_and_time(df)
    users = df.groupby("user_id")
    out = df.assign(prev=users["ts"].shift(), next=users["ts"].shift(-1))
    return out[["id", "prev", "next"]]


def diff_ts_by_user(df):
    df = by_user_and_time(df)
    users = df.groupby("user_id")
    out = df.assign(gap=users["ts"].diff(), gap2=users["ts"].diff(2))
    return out[["id", "gap", "gap2"]]


def shift_int_by_user(df):
    df = by_user_and_time(df)
    users = df.groupby("user_id")
    out = df.assign(prev_x=users["x"].shift(), next_x=users["x"].shift(-1))
    return out[["id", "prev_x", "next_x"]]


def cumsum_by_user(df):
    df = by_user_and_time(df)
    out = df.assign(running=df.groupby("user_id")["x"].cumsum())
    return out[["id", "running"]]


def with_session_starts(df):
    """The frame sorted, with each row's gap to its user's previous event and
    1 in is_new where it starts a session: it has no previous event of its
    user (or no user), or the gap is over 30 minutes."""
    df = by_user_and_time(df)
    df = df.assign(gap=df.groupby("user_id")["ts"].diff())
    return df.assign(is_new=(df["gap"].isna() | (df["gap"] > THIRTY_MINUTES)).astype("int64"))


def sessions(df):
    df = with_session_starts(df)
    out = df.assign(session_no=df.groupby("user_id")["is_new"].cumsum())
    return out[["id", "gap", "is_new", "session_no"]]


def next_kept_start(df):
    df = with_session_starts(df)
    starts = df[df["is_new"] == 1]
    out = starts.assign(next_start=starts.groupby("user_id")["ts"].shift(-1))
    return out[["id", "next_start"]]


def empty_events(df):
    df = by_user_and_time(df)
    users = df.groupby("user_id")
    out = df.assign(prev=users["ts"].shift(), gap=users["ts"].diff(), running=users["x"].cumsum())
    return out[["id", "prev", "gap", "running"]]


def ranks(by=None, ascending=True, na_option="keep"):
    """The program that ranks `v` by each of the five methods, plain and with
    pct=True, over the frame sorted by id; of the whole column, or of each
    group of the column `by`."""

    def program(df):
        df = df.sort_values("id")
        source = df["v"] if by is None else df.groupby(by)["v"]
        columns = {}
        for method in METHODS:
            plain, pct = RANK_NAMES[method]
            columns[plain] = source.rank(method=method, ascending=ascending, na_option=na_option)
            columns[pct] = source.rank(method=method, ascending=ascending, na_option=na_option, pct=True)
        out = df.assign(**columns)
        return out[["id"] + [c.name for c in RANK_COLUMNS[1:]]]

    return program


def empty_ranks(df):
    return ranks("g")(df)


CASES = [
    Case("cumsum_by_user", "events", cumsum_by_user, [Column("id", "int"), Column("running", "int")]),
    Case(
        "diff_ts",
        "events",
        diff_ts,
        [Column("id", "int"), Column("gap", "us"), Column("back", "us"), Column("gap_ms", "ms")],
    ),
    Case(
        "diff_ts_by_user",
        "events",
        diff_ts_by_user,
        [Column("id", "int"), Column("gap", "us"), Column("gap2", "us")],
    ),
    Case(
        "empty_events",
        "empty_events",
        empty_events,
        [Column("id", "int"), Column("prev", "us"), Column("gap", "us"), Column("running", "int")],
    ),
    Case("next_kept_start", "events", next_kept_start, [Column("id", "int"), Column("next_start", "us")]),
    Case("rank_bottom", "sales", ranks(na_option="bottom"), RANK_COLUMNS),
    Case("rank_by_group", "sales", ranks("g"), RANK_COLUMNS),
    Case(
        "rank_by_group_desc_bottom",
        "sales",
        ranks("g", ascending=False, na_option="bottom"),
        RANK_COLUMNS,
    ),
    Case("rank_desc", "sales", ranks(ascending=False), RANK_COLUMNS),
    Case("rank_empty", "empty_sales", empty_ranks, RANK_COLUMNS),
    Case("rank_keep", "sales", ranks(), RANK_COLUMNS),
    Case("rank_top", "sales", ranks(na_option="top"), RANK_COLUMNS),
    Case(
        "sessions",
        "events",
        sessions,
        [Column("id", "int"), Column("gap", "us"), Column("is_new", "int"), Column("session_no", "int")],
    ),
    Case(
        "shift_int_by_user",
        "events",
        shift_int_by_user,
        [Column("id", "int"), Column("prev_x", "int"), Column("next_x", "int")],
    ),
    Case(
        "shift_ts",
        "events",
        shift_ts,
        [Column("id", "int"), Column("prev", "us"), Column("next2", "us"), Column("prev_ms", "ms")],
    ),
    Case(
        "shift_ts_by_user",
        "events",
        shift_ts_by_user,
        [Column("id", "int"), Column("prev", "us"), Column("next", "us")],
    ),
]


# ---- the committed answers --------------------------------------------------


def answer_path(lib_dir, name):
    return os.path.join(lib_dir, "expected", name + ".tsv")


def table_path(lib_dir, table):
    path = os.path.join(lib_dir, table + ".parquet")
    assert os.path.isfile(path), "the staged table {} is missing".format(path)
    return path


def parse_answer(text, columns):
    """The rows of a committed answer as {column name: list}, in file order:
    the first line names the columns, a cell is tab separated and an empty
    one is NULL, a "float" cell is a float and any other an int."""
    lines = text.split("\n")
    assert lines[-1] == "", "an answer ends with a line feed"
    header, rows = lines[0].split("\t"), lines[1:-1]
    assert header == [c.name for c in columns], "the answer's columns are {}, not {}".format(
        header, [c.name for c in columns]
    )
    out = {c.name: [] for c in columns}
    for line in rows:
        cells = line.split("\t")
        assert len(cells) == len(columns), "a row has {} cells, not {}: {!r}".format(len(cells), len(columns), line)
        for column, cell in zip(columns, cells):
            if cell == "":
                out[column.name].append(None)
            else:
                out[column.name].append(float(cell) if column.kind == "float" else int(cell))
    return out


def read_answer(lib_dir, case):
    with open(answer_path(lib_dir, case.name), encoding="utf-8", newline="") as f:
        return parse_answer(f.read(), case.columns)


def difference(got, want, columns):
    """None when the answers {column: list} are equal, else a sentence naming
    the first column and row that differ. Numbers are equal by value, exactly,
    and NULL only to NULL."""
    for column in columns:
        a, b = got[column.name], want[column.name]
        if len(a) != len(b):
            return "column {} has {} rows, not {}".format(column.name, len(a), len(b))
        for row, (x, y) in enumerate(zip(a, b)):
            if (x is None) != (y is None) or (x is not None and x != y):
                return "column {} row {}: {!r}, not {!r} (id {!r})".format(
                    column.name, row, x, y, got["id"][row] if "id" in got else None
                )
    return None


# ---- the answers of komira and of pandas ------------------------------------


def komira_answer(path, case):
    """The answer of the case's program over the Parquet file `path` in the
    komira frame, {column: list}, rows in id order. The Arrow types are held
    to the kind: a timestamp or duration of the unit the kind names, an
    integer, a float64."""
    import pyarrow as pa
    import pyarrow.compute as pc

    with komira.Session() as session:
        table = case.program(komira.read_parquet(path, session=session)).materialize().to_arrow()
    assert table.column_names == [c.name for c in case.columns], table.column_names
    table = table.sort_by("id")
    out = {}
    for column in case.columns:
        values = table[column.name]
        t = values.type
        if column.kind == "int":
            assert pa.types.is_integer(t), "{} is {}, not an integer".format(column.name, t)
        elif column.kind == "float":
            assert t == pa.float64(), "{} is {}, not float64".format(column.name, t)
        else:
            assert pa.types.is_timestamp(t) or pa.types.is_duration(t), "{} is {}".format(column.name, t)
            assert t.unit == column.kind, "{} is in {}, not {}".format(column.name, t.unit, column.kind)
            values = pc.cast(values, pa.int64())
        out[column.name] = values.to_pylist()
    return out


def pandas_answer(path, case):
    """The answer of the same program over the same file in pandas itself,
    {column: list}, rows in id order, NaN and NaT as None and a time as its
    count of microseconds or milliseconds."""
    import pandas as pd

    frame = case.program(pd.read_parquet(path))
    frame = frame.sort_values("id")
    assert list(frame.columns) == [c.name for c in case.columns], list(frame.columns)
    out = {}
    for column in case.columns:
        values = []
        for v in frame[column.name].tolist():
            if v is None or v is pd.NaT or (isinstance(v, float) and v != v):
                values.append(None)
            elif column.kind == "float":
                values.append(float(v))
            elif column.kind == "int":
                assert float(v) == int(v), "{} holds {!r}, which is not a whole number".format(column.name, v)
                values.append(int(v))
            else:
                span = v - pd.Timestamp(0) if isinstance(v, pd.Timestamp) else v
                values.append(span // pd.Timedelta(1, unit=column.kind))
        out[column.name] = values
    return out


def failures_of(check):
    """The problems `check(case)` raises over every case, one line each."""
    problems = []
    for case in CASES:
        try:
            check(case)
        except AssertionError as e:
            problems.append("{}: {}".format(case.name, e))
    return problems


def assert_no_problems(problems):
    assert not problems, "{} case(s) failed:\n  {}".format(len(problems), "\n  ".join(problems))


# ---- tests ------------------------------------------------------------------


def test_every_committed_answer_is_read_by_exactly_one_case(lib_dir):
    staged = sorted(os.listdir(os.path.join(lib_dir, "expected")))
    assert all(name.endswith(".tsv") for name in staged), staged
    read = collections.Counter(case.name + ".tsv" for case in CASES)
    assert sorted(read) == staged, "the cases are {}, the staged answers {}".format(sorted(read), staged)
    assert all(n == 1 for n in read.values()), "a case name is used twice: {}".format(read)
    for case in CASES:
        assert os.path.isfile(answer_path(lib_dir, case.name))
        table_path(lib_dir, case.table)


def test_the_committed_answers_have_the_rows_the_cases_rely_on(lib_dir):
    """The empty cases have no row, the others have, and every id of an answer
    is the file's id once."""
    for case in CASES:
        want = read_answer(lib_dir, case)
        empty = case.table.startswith("empty_")
        assert (len(want["id"]) == 0) == empty, "{}: {} rows".format(case.name, len(want["id"]))
        assert len(set(want["id"])) == len(want["id"]), case.name
        assert want["id"] == sorted(want["id"]), "{}: rows are not in id order".format(case.name)


def test_komira_frame_answers_equal_the_committed_answers(lib_dir):
    def check(case):
        got = komira_answer(table_path(lib_dir, case.table), case)
        why = difference(got, read_answer(lib_dir, case), case.columns)
        assert why is None, why

    assert_no_problems(failures_of(check))


def test_committed_answers_equal_pandas_own_answers(lib_dir):
    def check(case):
        got = pandas_answer(table_path(lib_dir, case.table), case)
        why = difference(got, read_answer(lib_dir, case), case.columns)
        assert why is None, why

    assert_no_problems(failures_of(check))


def test_the_answer_reader_and_comparison_tell_a_different_answer_apart():
    columns = [Column("id", "int"), Column("gap", "us"), Column("r", "float")]
    text = "id\tgap\tr\n1\t\t0.5\n2\t30\t\n"
    want = parse_answer(text, columns)
    assert want == {"id": [1, 2], "gap": [None, 30], "r": [0.5, None]}
    assert difference(want, parse_answer(text, columns), columns) is None
    assert difference(parse_answer(text.replace("30", "31"), columns), want, columns) is not None
    assert difference(parse_answer(text.replace("0.5", "0.25"), columns), want, columns) is not None
    assert difference(parse_answer(text.replace("\t\t0.5", "\t7\t0.5"), columns), want, columns) is not None
    assert difference({"id": [1], "gap": [None], "r": [0.5]}, want, columns) is not None
    assert parse_answer("id\tgap\tr\n", columns) == {"id": [], "gap": [], "r": []}


def test_a_duration_compared_with_a_timedelta_equals_the_comparison_of_its_microseconds(lib_dir):
    """`gap > timedelta` and the other five comparisons, the literal on either
    side, equal the comparison of the committed gaps in microseconds with the
    literal's microseconds; a missing gap gives a missing answer."""
    import pyarrow as pa

    case = next(c for c in CASES if c.name == "sessions")
    gaps = dict(zip(*(read_answer(lib_dir, case)[k] for k in ("id", "gap"))))
    assert None in gaps.values() and any(g is not None and g > 1800000000 for g in gaps.values())
    comparisons = {
        "gt": (lambda s, t: s > t, lambda g, t: g > t),
        "ge": (lambda s, t: s >= t, lambda g, t: g >= t),
        "lt": (lambda s, t: s < t, lambda g, t: g < t),
        "le": (lambda s, t: s <= t, lambda g, t: g <= t),
        "eq": (lambda s, t: s == t, lambda g, t: g == t),
        "ne": (lambda s, t: s != t, lambda g, t: g != t),
        "literal_on_the_left_gt": (lambda s, t: t > s, lambda g, t: t > g),
        "literal_on_the_left_le": (lambda s, t: t <= s, lambda g, t: t <= g),
    }
    path = table_path(lib_dir, "events")
    for seconds in (900, 1800, 3900):
        td = datetime.timedelta(seconds=seconds)
        ticks = seconds * 1000000
        with komira.Session() as session:
            df = by_user_and_time(komira.read_parquet(path, session=session))
            df = df.assign(gap=df.groupby("user_id")["ts"].diff())
            frame = df.assign(**{name: ours(df["gap"], td) for name, (ours, _) in comparisons.items()})
            table = frame.materialize().to_arrow().sort_by("id")
        assert table["id"].to_pylist() == sorted(gaps), seconds
        for name, (_, model) in comparisons.items():
            want = [None if g is None else model(g, ticks) for _, g in sorted(gaps.items())]
            assert table[name].type == pa.bool_(), (name, table[name].type)
            assert table[name].to_pylist() == want, "{} {}s".format(name, seconds)


def test_a_timedelta_that_is_not_whole_ticks_of_the_column_is_refused_by_name(lib_dir):
    path = table_path(lib_dir, "events")
    with komira.Session() as session:
        df = by_user_and_time(komira.read_parquet(path, session=session))
        gap_ms = df["tms"].diff()
        try:
            gap_ms > datetime.timedelta(microseconds=1500)
        except komira.UnsupportedOperation as e:
            message = str(e)
        else:
            raise AssertionError("a timedelta of 1500 microseconds against milliseconds was not refused")
    assert "timedelta" in message, message
    # A whole number of milliseconds is accepted.
    with komira.Session() as session:
        df = by_user_and_time(komira.read_parquet(path, session=session))
        df.assign(big=df["tms"].diff() > datetime.timedelta(milliseconds=1500)).materialize().to_arrow()


def test_notna_and_isna_of_a_duration_count_the_gaps_the_committed_answer_holds(lib_dir):
    case = next(c for c in CASES if c.name == "diff_ts_by_user")
    want = read_answer(lib_dir, case)["gap"]
    with komira.Session() as session:
        df = by_user_and_time(komira.read_parquet(table_path(lib_dir, "events"), session=session))
        gap = df.groupby("user_id")["ts"].diff()
        table = df.assign(has=gap.notna(), lacks=gap.isna()).materialize().to_arrow().sort_by("id")
    assert table["has"].to_pylist() == [g is not None for g in want]
    assert table["lacks"].to_pylist() == [g is None for g in want]


def test_a_difference_of_two_timestamps_of_different_units_is_refused_by_name(lib_dir):
    with komira.Session() as session:
        df = by_user_and_time(komira.read_parquet(table_path(lib_dir, "events"), session=session))
        try:
            df.assign(both=df["ts"] - df["tms"]).materialize()
        except komira.UnsupportedOperation as e:
            message = str(e)
        else:
            raise AssertionError("ts - tms, microseconds less milliseconds, was not refused")
    assert "timestamp" in message.lower(), message


def test_the_difference_of_two_timestamps_of_one_unit_is_a_duration_of_the_unit(lib_dir):
    import pyarrow as pa

    with komira.Session() as session:
        df = by_user_and_time(komira.read_parquet(table_path(lib_dir, "events"), session=session))
        out = df.assign(span=df["ts"] - df["ts"], span_ms=df["tms"] - df["tms"])
        table = out.materialize().to_arrow()
    assert table["span"].type == pa.duration("us"), table["span"].type
    assert table["span_ms"].type == pa.duration("ms"), table["span_ms"].type
    ids = {i: n for i, n in zip(table["id"].to_pylist(), table["span"].to_pylist())}
    assert ids[11] is None and ids[1] == datetime.timedelta(0)


def test_pct_change_of_a_timestamp_stays_refused(lib_dir):
    with komira.Session() as session:
        df = by_user_and_time(komira.read_parquet(table_path(lib_dir, "events"), session=session))
        try:
            df.assign(p=df["ts"].pct_change()).materialize()
        except komira.UnsupportedOperation:
            return
    raise AssertionError("pct_change of a timestamp column was not refused")


def test_rank_first_of_an_unsorted_frame_is_refused_telling_to_sort(lib_dir):
    with komira.Session() as session:
        df = komira.read_parquet(table_path(lib_dir, "sales"), session=session)
        for source in (df["v"], df.groupby("g")["v"]):
            try:
                source.rank(method="first")
            except komira.UnsupportedOperation as e:
                assert "sort" in str(e), str(e)
            else:
                raise AssertionError("rank(method='first') of an unsorted frame was not refused")


def test_groupby_shift_of_an_unsorted_frame_is_refused_telling_to_sort(lib_dir):
    with komira.Session() as session:
        df = komira.read_parquet(table_path(lib_dir, "events"), session=session)
        for build in (lambda g: g["ts"].shift(), lambda g: g["ts"].diff()):
            try:
                build(df.groupby("user_id"))
            except komira.UnsupportedOperation as e:
                assert "sort" in str(e), str(e)
            else:
                raise AssertionError("a groupby shift or diff of an unsorted frame was not refused")


def test_groupby_shift_and_diff_refuse_the_keywords_a_series_refuses(lib_dir):
    with komira.Session() as session:
        df = by_user_and_time(komira.read_parquet(table_path(lib_dir, "events"), session=session))
        users = df.groupby("user_id")
        for build in (
            lambda: users["ts"].shift(freq="D"),
            lambda: users["ts"].shift(fill_value=0),
            lambda: users["ts"].shift(suffix="_prev"),
            lambda: users["ts"].shift(axis=1),
        ):
            try:
                build()
            except komira.UnsupportedOperation:
                continue
            raise AssertionError("a groupby shift keyword that a Series refuses was accepted")


PURE = [
    test_the_answer_reader_and_comparison_tell_a_different_answer_apart,
]

WITH_FILES = [
    test_every_committed_answer_is_read_by_exactly_one_case,
    test_the_committed_answers_have_the_rows_the_cases_rely_on,
]

WITH_LIBRARY = [
    test_a_difference_of_two_timestamps_of_different_units_is_refused_by_name,
    test_a_duration_compared_with_a_timedelta_equals_the_comparison_of_its_microseconds,
    test_a_timedelta_that_is_not_whole_ticks_of_the_column_is_refused_by_name,
    test_committed_answers_equal_pandas_own_answers,
    test_groupby_shift_and_diff_refuse_the_keywords_a_series_refuses,
    test_groupby_shift_of_an_unsorted_frame_is_refused_telling_to_sort,
    test_komira_frame_answers_equal_the_committed_answers,
    test_notna_and_isna_of_a_duration_count_the_gaps_the_committed_answer_holds,
    test_pct_change_of_a_timestamp_stays_refused,
    test_rank_first_of_an_unsorted_frame_is_refused_telling_to_sort,
    test_the_difference_of_two_timestamps_of_one_unit_is_a_duration_of_the_unit,
]


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    for test in PURE:
        test()
    for test in WITH_FILES:
        test(lib_dir)
    # The library is loaded before pyarrow and pandas are imported.
    _native.load(os.path.join(lib_dir, "libkomira"))
    for test in WITH_LIBRARY:
        test(lib_dir)
    print(
        "frame window answers: {} cases equal the committed DuckDB answers and pandas' own over libkomira {}".format(
            len(CASES), komira.abi_version()
        )
    )


if __name__ == "__main__":
    main(sys.argv[1:])
