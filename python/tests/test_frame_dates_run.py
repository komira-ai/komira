"""The date and timestamp verbs of both skins on the real libkomira, each held
to the answer the pinned DuckDB gave for the same question. The answers are
committed in src/tests/conformance/komira_frame_dates_conformance (its README
says how they are made); no answer here is worked out by komira or by hand.

Each case builds a frame over that package's Parquet tables, runs it through
komira_plan_stream, and compares every cell, in `k` order, with the case's
committed `.tsv`, and each column's Arrow type with the type pandas 3.0.6 or
polars 1.44.2 gives:

- test_pandas_date_and_timestamp_differences: `(b - a).dt.days` of two dates,
  `(tb - ta).dt.days` (floor) and `.dt.total_seconds()` of two timestamps, and
  a timestamp column minus a `datetime`; a null on either side gives null;
- test_pandas_date_and_timestamp_plus_a_timedelta: a date plus or minus a
  `timedelta` of whole days or of 36 hours is a timestamp[us]; a timestamp
  plus one day and a microsecond, and minus 30 minutes, keeps its unit; the
  rows cross 1970-01-01, a leap day and a year end;
- test_pandas_to_datetime_of_epoch_counts: `to_datetime(n, unit=)` for "s",
  "ms", "us" and "ns" reads the count in that unit, before 1970 too;
- test_pandas_to_datetime_of_text_and_dt_date: `to_datetime(format=)`, the
  ISO forms with no format (a space or a `T`, a fraction of one to six
  digits), `errors="coerce"` (a month 13, a February 30, an empty text, a
  word, an hour 24 and a minute 61 give null; a one-digit month parses), and
  `.dt.date` of a timestamp column and of the parsed text;
- test_polars_date_and_timestamp_differences: `.dt.total_days()` of two
  dates, and of two timestamps `total_days()` and `total_seconds()` truncate
  toward zero while `total_seconds(fractional=True)` is a float;
- test_polars_dates_and_timestamps_plus_a_timedelta: a Date plus or minus
  `timedelta(days=7)` stays a Date; a Datetime moves by a timedelta;
- test_polars_epoch_and_from_epoch: `.dt.epoch` in "s", "ms", "us", "ns" and
  "d" floors before 1970; a Date's epoch in days and seconds; `from_epoch` in
  every unit, a day count out to 0001-01-01 and 7849-08-11;
- test_polars_text_to_date_and_datetime: `str.to_date`, `str.to_datetime`
  (ISO, a format, `time_unit="ms"` dropping the microseconds),
  `str.strptime` of a pyarrow type, and `strict=False` giving null for each
  text that does not parse;
- test_a_text_that_does_not_parse_fails_the_query: `errors="raise"` and
  `strict=True` over a table with bad texts fail the query, and the error
  says the value does not match the format;
- test_every_verb_over_no_rows: each verb over a table with no rows gives no
  rows, with the same column types as over rows.

The test is a stanza of python/tests/BUCK (`frame_dates_run_test`), on
CPython 3.13, with the generated plan modules, protobuf and pyarrow.

    test_frame_dates_run.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`, `<dir>/tables/<t>.parquet`
the package's input tables and `<dir>/answers/<case>.tsv` its committed
answers (`--runtime-dir`, which the rule passes, is not read).
"""

import datetime
import os
import sys

import pyarrow as pa
import pyarrow.compute as pc

import komira
import komira.pl as kpl
from komira import _native

DAY = datetime.timedelta(days=1)
EPOCH = datetime.datetime(1970, 1, 1)
TICKS = {"s": 1, "ms": 1_000, "us": 1_000_000, "ns": 1_000_000_000}
WIDTH = {"s": 0, "ms": 3, "us": 6, "ns": 9}

ISO = None
US = "%m/%d/%Y"


def cell(column, i):
    """Cell `i` of an Arrow column as DuckDB's TSV writes it: empty for a
    null, a timestamp with the trailing zeros of its fraction trimmed."""
    if not column[i].is_valid:
        return ""
    kind = column.type
    if pa.types.is_timestamp(kind):
        count = pc.cast(column, pa.int64())[i].as_py()
        seconds, part = divmod(count, TICKS[kind.unit])
        moment = EPOCH + datetime.timedelta(seconds=seconds)
        text = "{:04d}-{:02d}-{:02d} {:02d}:{:02d}:{:02d}".format(
            moment.year, moment.month, moment.day, moment.hour, moment.minute, moment.second
        )
        if part:
            text += "." + str(part).rjust(WIDTH[kind.unit], "0").rstrip("0")
        return text
    if pa.types.is_date32(kind):
        day = EPOCH.date() + datetime.timedelta(days=pc.cast(column, pa.int32())[i].as_py())
        return "{:04d}-{:02d}-{:02d}".format(day.year, day.month, day.day)
    value = column[i].as_py()
    return repr(value) if isinstance(value, float) else str(value)


def answer(lib_dir, case):
    """The committed answer of `case`: its header and its rows of text."""
    with open(os.path.join(lib_dir, "answers", case + ".tsv"), encoding="utf-8") as f:
        lines = f.read().split("\n")
    assert lines[-1] == "", (case, "no final newline")
    rows = [line.split("\t") for line in lines[:-1]]
    return rows[0], rows[1:]


def check(lib_dir, case, table, types):
    """`table` (an Arrow table with `k`) equals `case`'s committed answer, and
    its columns have `types` ({name: Arrow type})."""
    header, rows = answer(lib_dir, case)
    for name, kind in types.items():
        assert table.schema.field(name).type == kind, (case, name, table.schema.field(name).type, kind)
    table = table.select(header).sort_by("k")
    got = [[cell(table.column(c), i) for c in header] for i in range(table.num_rows)]
    assert got == rows, (case, got, rows)


def path(lib_dir, table):
    return os.path.join(lib_dir, "tables", table + ".parquet")


def pandas_frame(lib_dir, table, s):
    return komira.read_parquet(path(lib_dir, table), session=s)


def pandas_result(df, names):
    return df[["k"] + names].materialize().to_arrow()


def polars_frame(lib_dir, table, s):
    return kpl.scan_parquet(path(lib_dir, table), session=s)


def test_pandas_date_and_timestamp_differences(lib_dir):
    with komira.Session() as s:
        df = pandas_frame(lib_dir, "dates", s)
        df["days"] = (df["b"] - df["a"]).dt.days
        check(lib_dir, "pd_date_sub_days", pandas_result(df, ["days"]), {"days": pa.int64()})

        df = pandas_frame(lib_dir, "dates", s)
        df["days"] = (df["tb"] - df["ta"]).dt.days
        df["total_seconds"] = (df["tb"] - df["ta"]).dt.total_seconds()
        types = {"days": pa.int64(), "total_seconds": pa.float64()}
        check(lib_dir, "pd_ts_sub", pandas_result(df, ["days", "total_seconds"]), types)

        df = pandas_frame(lib_dir, "dates", s)
        df["total_seconds"] = (df["ta"] - datetime.datetime(2026, 9, 1)).dt.total_seconds()
        check(lib_dir, "pd_ts_minus_literal", pandas_result(df, ["total_seconds"]), {"total_seconds": pa.float64()})


def test_pandas_date_and_timestamp_plus_a_timedelta(lib_dir):
    with komira.Session() as s:
        df = pandas_frame(lib_dir, "dates", s)
        df["plus"] = df["a"] + datetime.timedelta(days=7)
        df["minus"] = df["a"] - datetime.timedelta(days=7)
        df["plus_36h"] = df["a"] + datetime.timedelta(hours=36)
        stamp = pa.timestamp("us")
        types = {"plus": stamp, "minus": stamp, "plus_36h": stamp}
        check(lib_dir, "pd_date_add_timedelta", pandas_result(df, ["plus", "minus", "plus_36h"]), types)

        df = pandas_frame(lib_dir, "dates", s)
        df["plus"] = df["ta"] + datetime.timedelta(days=1, microseconds=1)
        df["minus"] = df["ta"] - datetime.timedelta(minutes=30)
        check(lib_dir, "pd_ts_add_timedelta", pandas_result(df, ["plus", "minus"]), {"plus": stamp, "minus": stamp})


def test_pandas_to_datetime_of_epoch_counts(lib_dir):
    with komira.Session() as s:
        df = pandas_frame(lib_dir, "dates", s)
        df["from_s"] = komira.to_datetime(df["s"], unit="s")
        df["from_ms"] = komira.to_datetime(df["ms"], unit="ms")
        df["from_us"] = komira.to_datetime(df["ms"], unit="us")
        df["from_ns"] = komira.to_datetime(df["ms"], unit="ns")
        names = ["from_s", "from_ms", "from_us", "from_ns"]
        types = {n: pa.timestamp(u) for n, u in zip(names, ("s", "ms", "us", "ns"))}
        check(lib_dir, "pd_to_datetime_unit", pandas_result(df, names), types)


def test_pandas_to_datetime_of_text_and_dt_date(lib_dir):
    stamp = pa.timestamp("us")
    with komira.Session() as s:
        df = pandas_frame(lib_dir, "texts", s)
        df["us"] = komira.to_datetime(df["us"], format=US)
        df["iso"] = komira.to_datetime(df["iso"])
        check(lib_dir, "pd_to_datetime_format", pandas_result(df, ["us", "iso"]), {"us": stamp, "iso": stamp})

        df = pandas_frame(lib_dir, "bad", s)
        df["us"] = komira.to_datetime(df["us"], format=US, errors="coerce")
        df["iso"] = komira.to_datetime(df["iso"], format="ISO8601", errors="coerce")
        check(lib_dir, "pd_to_datetime_coerce", pandas_result(df, ["us", "iso"]), {"us": stamp, "iso": stamp})

        df = pandas_frame(lib_dir, "dates", s)
        df["date"] = df["ta"].dt.date
        check(lib_dir, "pd_dt_date", pandas_result(df, ["date"]), {"date": pa.date32()})

        df = pandas_frame(lib_dir, "texts", s)
        df["date"] = komira.to_datetime(df["us"], format=US).dt.date
        check(lib_dir, "pd_dt_date_of_parsed", pandas_result(df, ["date"]), {"date": pa.date32()})


def test_polars_date_and_timestamp_differences(lib_dir):
    with komira.Session() as s:
        lf = polars_frame(lib_dir, "dates", s)
        out = lf.select(kpl.col("k"), (kpl.col("b") - kpl.col("a")).dt.total_days().alias("total_days"))
        check(lib_dir, "pl_date_sub_total_days", out.collect().to_arrow(), {"total_days": pa.int64()})

        gap = kpl.col("tb") - kpl.col("ta")
        out = lf.select(
            kpl.col("k"),
            gap.dt.total_days().alias("total_days"),
            gap.dt.total_seconds().alias("total_seconds"),
            gap.dt.total_seconds(fractional=True).alias("total_seconds_fractional"),
        )
        types = {"total_days": pa.int64(), "total_seconds": pa.int64(), "total_seconds_fractional": pa.float64()}
        check(lib_dir, "pl_ts_sub_total", out.collect().to_arrow(), types)


def test_polars_dates_and_timestamps_plus_a_timedelta(lib_dir):
    with komira.Session() as s:
        lf = polars_frame(lib_dir, "dates", s)
        week = datetime.timedelta(days=7)
        out = lf.select(
            kpl.col("k"), (kpl.col("a") + week).alias("plus"), (kpl.col("a") - week).alias("minus")
        )
        check(lib_dir, "pl_date_add_days", out.collect().to_arrow(), {"plus": pa.date32(), "minus": pa.date32()})

        out = lf.select(
            kpl.col("k"),
            (kpl.col("ta") + datetime.timedelta(days=1, microseconds=1)).alias("plus"),
            (kpl.col("ta") - datetime.timedelta(minutes=30)).alias("minus"),
        )
        stamp = pa.timestamp("us")
        check(lib_dir, "pl_ts_add_timedelta", out.collect().to_arrow(), {"plus": stamp, "minus": stamp})


def test_polars_epoch_and_from_epoch(lib_dir):
    with komira.Session() as s:
        lf = polars_frame(lib_dir, "dates", s)
        ta, a = kpl.col("ta").dt, kpl.col("a").dt
        out = lf.select(
            kpl.col("k"),
            ta.epoch("s").alias("s"),
            ta.epoch("ms").alias("ms"),
            ta.epoch().alias("us"),
            ta.epoch("ns").alias("ns"),
            ta.epoch("d").alias("d"),
            a.epoch("d").alias("a_d"),
            a.epoch("s").alias("a_s"),
        )
        types = {n: pa.int64() for n in ("s", "ms", "us", "ns", "a_s")}
        types.update({"d": pa.int32(), "a_d": pa.int32()})
        check(lib_dir, "pl_epoch", out.collect().to_arrow(), types)

        out = lf.select(
            kpl.col("k"),
            kpl.from_epoch("s").alias("s"),
            kpl.from_epoch(kpl.col("ms"), time_unit="ms").alias("ms"),
            kpl.from_epoch("ms", time_unit="us").alias("us"),
            kpl.from_epoch("ms", time_unit="ns").alias("ns"),
            kpl.from_epoch("d", time_unit="d").alias("d"),
        )
        types = {n: pa.timestamp("us") for n in ("s", "ms", "us")}
        types.update({"ns": pa.timestamp("ns"), "d": pa.date32()})
        check(lib_dir, "pl_from_epoch", out.collect().to_arrow(), types)


def test_polars_text_to_date_and_datetime(lib_dir):
    stamp = pa.timestamp("us")
    with komira.Session() as s:
        lf = polars_frame(lib_dir, "texts", s)
        out = lf.select(
            kpl.col("k"),
            kpl.col("day").str.to_date().alias("day"),
            kpl.col("us").str.strptime(pa.date32(), US).alias("us"),
        )
        check(lib_dir, "pl_to_date", out.collect().to_arrow(), {"day": pa.date32(), "us": pa.date32()})

        out = lf.select(
            kpl.col("k"),
            kpl.col("us").str.to_datetime(US).alias("us"),
            kpl.col("iso").str.to_datetime().alias("iso"),
            kpl.col("iso").str.strptime(pa.timestamp("ms")).alias("iso_ms"),
        )
        types = {"us": stamp, "iso": stamp, "iso_ms": pa.timestamp("ms")}
        check(lib_dir, "pl_to_datetime", out.collect().to_arrow(), types)

        lf = polars_frame(lib_dir, "bad", s)
        out = lf.select(
            kpl.col("k"),
            kpl.col("us").str.to_datetime(US, strict=False).alias("us"),
            kpl.col("iso").str.to_datetime(strict=False).alias("iso"),
        )
        check(lib_dir, "pl_strict_false", out.collect().to_arrow(), {"us": stamp, "iso": stamp})


def fails(run, text):
    """`run()` fails, with an error whose message holds `text`."""
    try:
        run()
    except komira.KomiraError as e:
        assert text in str(e), (str(e), text)
        return
    raise AssertionError("the query ran: " + text)


def test_a_text_that_does_not_parse_fails_the_query(lib_dir):
    with komira.Session() as s:
        df = pandas_frame(lib_dir, "bad", s)
        df["us"] = komira.to_datetime(df["us"], format=US)
        fails(
            lambda: pandas_result(df, ["us"]),
            "to_datetime: a value does not match the format '%m/%d/%Y', or names a day or a time that does not exist",
        )
        lf = polars_frame(lib_dir, "bad", s)
        out = lf.select(kpl.col("k"), kpl.col("iso").str.to_datetime().alias("iso"))
        fails(
            lambda: out.collect().to_arrow(),
            "str.to_datetime: a value does not match the format ISO 8601 (YYYY-MM-DD, then optionally T or a space and "
            "HH:MM:SS[.ffffff]), or names a day or a time that does not exist",
        )


def test_every_verb_over_no_rows(lib_dir):
    stamp = pa.timestamp("us")
    with komira.Session() as s:
        df = pandas_frame(lib_dir, "empty", s)
        df["days"] = (df["b"] - df["a"]).dt.days
        df["total_seconds"] = (df["tb"] - df["ta"]).dt.total_seconds()
        df["plus"] = df["a"] + DAY
        df["from_s"] = komira.to_datetime(df["s"], unit="s")
        df["date"] = df["ta"].dt.date
        types = {"days": pa.int64(), "total_seconds": pa.float64(), "plus": stamp, "from_s": pa.timestamp("s")}
        types["date"] = pa.date32()
        check(lib_dir, "empty", pandas_result(df, list(types)), types)

        df = pandas_frame(lib_dir, "empty_texts", s)
        df["us"] = komira.to_datetime(df["us"], format=US)
        check(lib_dir, "empty", pandas_result(df, ["us"]), {"us": stamp})

        lf = polars_frame(lib_dir, "empty", s)
        out = lf.select(
            kpl.col("k"),
            (kpl.col("b") - kpl.col("a")).dt.total_days().alias("total_days"),
            (kpl.col("a") + DAY).alias("plus"),
            kpl.col("ta").dt.epoch("s").alias("epoch"),
            kpl.from_epoch("d", time_unit="d").alias("d"),
        )
        types = {"total_days": pa.int64(), "plus": pa.date32(), "epoch": pa.int64(), "d": pa.date32()}
        check(lib_dir, "empty", out.collect().to_arrow(), types)

        lf = polars_frame(lib_dir, "empty_texts", s)
        out = lf.select(kpl.col("k"), kpl.col("day").str.to_date().alias("day"))
        check(lib_dir, "empty", out.collect().to_arrow(), {"day": pa.date32()})


TESTS = [
    test_pandas_date_and_timestamp_differences,
    test_pandas_date_and_timestamp_plus_a_timedelta,
    test_pandas_to_datetime_of_epoch_counts,
    test_pandas_to_datetime_of_text_and_dt_date,
    test_polars_date_and_timestamp_differences,
    test_polars_dates_and_timestamps_plus_a_timedelta,
    test_polars_epoch_and_from_epoch,
    test_polars_text_to_date_and_datetime,
    test_a_text_that_does_not_parse_fails_the_query,
    test_every_verb_over_no_rows,
]


def main(args):
    # Absolute, since the paths the rule passes are relative to where the
    # action started.
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))
    for test in TESTS:
        test(lib_dir)
        print("ok", test.__name__)


if __name__ == "__main__":
    main(sys.argv[1:])
