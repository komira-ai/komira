"""The date and datetime functions of komira.pl (komira/pl/_dt.py): Date and
Datetime subtraction and `timedelta` arithmetic, `dt.epoch`,
`dt.total_days`, `dt.total_seconds`, `from_epoch` and `str.to_date`,
`str.to_datetime` and `str.strptime`, with no libkomira: frames over a
stand-in session whose file schema is written here. The values are held by
test_frame_dates_run.py (on the real libkomira, against DuckDB's answers) and
by plan/test_frame_dates.py (the shared lowering); this file holds the types
polars 1.44.2 gives, the arguments each function takes, and every refusal.
Checked:

- test_each_function_has_polars_type: Duration('us') of two Dates, the unit
  of two Datetimes, a Date plus whole days stays a Date, a Datetime keeps
  its unit, `epoch` is Int64 or Int32 for "d", `total_*` Int64 or Float64
  with `fractional=True`, `from_epoch` Datetime('us') for "s", "ms", "us",
  Datetime('ns') for "ns", a Date for "d", and parsing gives a Date or the
  Datetime of `time_unit` or of the pyarrow dtype;
- test_from_epoch_takes_a_name_or_an_expression: a column name and a
  `col(...)` build one node, and its default unit is "s";
- test_strptime_reads_pyarrow_types_and_their_text: date32(), "date32",
  "date32[day]" and timestamp("ms" | "us" | "ns") as objects and as text;
- test_each_refusal_of_the_arithmetic_by_full_message,
  test_each_refusal_of_epoch_and_totals_by_full_message,
  test_each_refusal_of_parsing_by_full_message: each refusal by class and
  exact message;
- test_from_epoch_is_a_module_function: it is in `komira.pl.__all__`.

    test_pl_dates.py
"""

import datetime
import os
import tempfile

import pyarrow as pa

import komira.pl as kpl
from komira import Session, UnsupportedOperation
from komira._plan._wire import arrow_id, field, pb

# Never opened: the stand-in answers its schema.
PATH = os.path.join(tempfile.gettempdir(), "pl_dates.parquet")
TYPES = [
    ("a", "date32"),
    ("b", "date32"),
    ("ta", "timestamp_us"),
    ("tb", "timestamp_us"),
    ("tm", "timestamp_ms"),
    ("tz", "timestamp_us"),
    ("s", "string"),
    ("n", "int64"),
    ("i", "int32"),
]
REASON = (
    "a Date or a Datetime takes - of one of its own kind, which gives a Duration, and + or - of a datetime.timedelta"
)


class StandIn(Session):
    """A session with no library: the schema from TYPES, plans recorded."""

    def __init__(self):
        self.ran = []

    def _parquet_schema(self, path):
        fields = [field(n, arrow_id(t), True) for n, t in TYPES]
        fields[5].tz = "UTC"
        return pb.WireSchema(fields=fields).SerializeToString()

    def _plan_stream(self, plan):
        self.ran.append(plan)
        return "result"

    def close(self):
        pass


SESSION = StandIn()
col = kpl.col


def lf():
    return kpl.scan_parquet(PATH, session=SESSION)


def schema(*exprs):
    return lf().select(*exprs).schema


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and e.args[0] == message, repr(e)


def test_each_function_has_polars_type():
    days = (col("b") - col("a")).alias("days")
    gap = (col("tb") - col("ta")).alias("gap")
    got = schema(
        days,
        gap,
        (col("tm") - col("tm")).alias("ms_gap"),
        (col("a") + datetime.timedelta(days=2)).alias("date_on"),
        (col("a") - datetime.timedelta(weeks=1)).alias("date_back"),
        (col("tm") + datetime.timedelta(milliseconds=5)).alias("ms_on"),
        (datetime.timedelta(minutes=1) + col("ta")).alias("us_on"),
        (datetime.datetime(2026, 9, 1) - col("ta")).alias("to_start"),
        (col("a") - datetime.date(2026, 9, 1)).alias("since"),
        col("ta").dt.epoch().alias("epoch_us"),
        col("ta").dt.epoch("d").alias("epoch_d"),
        col("a").dt.epoch("ms").alias("date_ms"),
        col("tm").dt.epoch("s").alias("ms_s"),
        col("tm").dt.epoch("ns").alias("ms_ns"),
        (col("b") - col("a")).dt.total_days().alias("total_days"),
        (col("tb") - col("ta")).dt.total_seconds(fractional=True).alias("fraction"),
        kpl.from_epoch("n").alias("from_s"),
        kpl.from_epoch("n", time_unit="ns").alias("from_ns"),
        kpl.from_epoch("i", time_unit="d").alias("from_d"),
        col("s").str.to_date().alias("date"),
        col("s").str.to_datetime(time_unit="ns").alias("ns"),
        col("s").str.strptime(pa.timestamp("ms"), "%Y-%m-%d %H:%M:%S%.f").alias("strp"),
    )
    want = {
        "days": pa.duration("us"),
        "gap": pa.duration("us"),
        "ms_gap": pa.duration("ms"),
        "date_on": pa.date32(),
        "date_back": pa.date32(),
        "ms_on": pa.timestamp("ms"),
        "us_on": pa.timestamp("us"),
        "to_start": pa.duration("us"),
        "since": pa.duration("us"),
        "epoch_us": pa.int64(),
        "epoch_d": pa.int32(),
        "date_ms": pa.int64(),
        "ms_s": pa.int64(),
        "ms_ns": pa.int64(),
        "total_days": pa.int64(),
        "fraction": pa.float64(),
        "from_s": pa.timestamp("us"),
        "from_ns": pa.timestamp("ns"),
        "from_d": pa.date32(),
        "date": pa.date32(),
        "ns": pa.timestamp("ns"),
        "strp": pa.timestamp("ms"),
    }
    assert got == want, got


def test_from_epoch_takes_a_name_or_an_expression():
    by_name = lf().select(kpl.from_epoch("n", time_unit="ms"))._plan
    by_expr = lf().select(kpl.from_epoch(col("n"), "ms"))._plan
    assert by_name == by_expr
    assert lf().select(kpl.from_epoch("n"))._plan == lf().select(kpl.from_epoch("n", time_unit="s"))._plan


def test_strptime_reads_pyarrow_types_and_their_text():
    for dtype, want in (
        (pa.date32(), pa.date32()),
        ("date32", pa.date32()),
        ("date32[day]", pa.date32()),
        (pa.timestamp("ms"), pa.timestamp("ms")),
        ("timestamp[us]", pa.timestamp("us")),
        (pa.timestamp("ns"), pa.timestamp("ns")),
    ):
        assert schema(col("s").str.strptime(dtype).alias("x")) == {"x": want}, dtype


def test_each_refusal_of_the_arithmetic_by_full_message():
    U = UnsupportedOperation
    td = datetime.timedelta(days=1)
    refuses(lambda: schema((col("a") - col("ta")).alias("x")), U, f"a Date - a Datetime('us') is not supported: {REASON}")
    refuses(lambda: schema((col("a") + col("n")).alias("x")), U, f"a Date + an int64 is not supported: {REASON}")
    refuses(lambda: schema((col("a") * td).alias("x")), U, f"a Date * a timedelta is not supported: {REASON}")
    refuses(lambda: schema((td - col("a")).alias("x")), U, f"a timedelta - a Date is not supported: {REASON}")
    refuses(lambda: schema((col("n") + td).alias("x")), U, f"an int64 + a timedelta is not supported: {REASON}")
    gap = col("b") - col("a")
    refuses(
        lambda: schema((gap + gap).alias("x")), U, f"a Duration('us') + a Duration('us') is not supported: {REASON}"
    )
    refuses(
        lambda: schema((col("ta") - col("tm")).alias("x")),
        U,
        "Datetime('us') - Datetime('ms') is not supported: the two Datetimes have different units; cast one to the "
        "other's unit first",
    )
    refuses(
        lambda: schema((col("a") + datetime.timedelta(hours=1)).alias("x")),
        U,
        "Date + datetime.timedelta(seconds=3600) is not supported: the timedelta is not a whole number of days, and "
        "a Date moves by whole days; cast the Date to a Datetime first",
    )
    refuses(
        lambda: schema((col("tm") + datetime.timedelta(microseconds=1)).alias("x")),
        U,
        "Datetime('ms') + timedelta: datetime.timedelta(microseconds=1) is not a whole number of ms, the unit of the "
        "column; a column of a finer unit holds it",
    )
    refuses(
        lambda: schema((col("tz") - col("ta")).alias("x")),
        U,
        "- of a Datetime with the time zone UTC is not supported: a komira Datetime is computed without a time zone",
    )


def test_each_refusal_of_epoch_and_totals_by_full_message():
    U = UnsupportedOperation
    units = "is not one of 'ns', 'us', 'ms', 's' or 'd'"
    refuses(lambda: schema(col("ta").dt.epoch("h")), U, f"dt.epoch: time_unit='h' {units}")
    refuses(lambda: schema(kpl.from_epoch("n", time_unit="h")), U, f"from_epoch: time_unit='h' {units}")
    refuses(
        lambda: schema(col("s").dt.epoch()),
        TypeError,
        "dt.epoch needs a Date or a Datetime expression, and this one is of type string",
    )
    refuses(lambda: schema(col("tz").dt.epoch()), U, "dt.epoch of a Datetime with the time zone UTC is not supported")
    refuses(
        lambda: schema(col("n").dt.total_days()),
        TypeError,
        "dt.total_days needs a Duration expression, and this one is of type int64",
    )
    refuses(
        lambda: schema((col("b") - col("a")).dt.total_seconds(fractional=1)),
        TypeError,
        "dt.total_seconds: fractional must be a bool, not int",
    )
    refuses(
        lambda: schema(kpl.from_epoch("s")),
        TypeError,
        "from_epoch needs an integer expression, and this one is of type string",
    )
    refuses(
        lambda: kpl.from_epoch(1),
        U,
        "from_epoch() takes a column name or an Expr, not an int: a Series or a list of values is data in memory, "
        "which a plan does not read",
    )


def test_each_refusal_of_parsing_by_full_message():
    U = UnsupportedOperation
    listed = "a format reads %Y, %m, %d, %H, %M, %S, %.f and %%, and other text as it is"
    refuses(
        lambda: schema(col("s").str.to_date("%Y-%j")),
        U,
        f"str.to_date: the format directive %j is not supported: {listed}",
    )
    refuses(
        lambda: schema(col("s").str.to_datetime("%Y %f")),
        U,
        f"str.to_datetime: the format directive %f is not supported: {listed}",
    )
    refuses(
        lambda: schema(col("s").str.to_date("%Y-%m-%d %H")),
        U,
        "str.to_date reads a date, and the format '%Y-%m-%d %H' names a time of day",
    )
    refuses(
        lambda: schema(col("n").str.to_date()),
        TypeError,
        "str.to_date needs a String expression, and this one is of type int64",
    )
    refuses(lambda: schema(col("s").str.to_date(strict=None)), TypeError, "str.to_date: strict must be a bool, not NoneType")
    refuses(
        lambda: schema((col("s") + "x").str.to_date()),
        U,
        "str.to_date reads a column of text, and this is an expression: add it as a column with with_columns first, "
        "then parse that column",
    )
    refuses(
        lambda: col("s").str.to_date(exact=False),
        U,
        "str.to_date: exact=False is not supported: the format matches the whole text",
    )
    refuses(
        lambda: col("s").str.to_datetime(time_zone="UTC"),
        U,
        "str.to_datetime: time_zone='UTC' is not supported: a komira Datetime has no time zone",
    )
    refuses(
        lambda: col("s").str.to_datetime(time_unit="s"),
        U,
        "str.to_datetime: time_unit='s' is not one of 'ms', 'us' or 'ns'",
    )
    refuses(
        lambda: col("s").str.to_datetime(ambiguous="earliest"),
        U,
        "str.to_datetime: ambiguous='earliest' is for a time zone; leave it 'raise'",
    )
    refuses(
        lambda: col("s").str.strptime(pa.date32(), ambiguous="null"),
        U,
        "str.strptime: ambiguous='null' is for a time zone; leave it 'raise'",
    )
    for dtype in ("int64", pa.timestamp("us", tz="UTC"), pa.timestamp("s"), 5):
        refuses(
            lambda dtype=dtype: col("s").str.strptime(dtype),
            U,
            f"str.strptime: the dtype {dtype!r} is not supported: give a pyarrow date32() or timestamp('ms' | 'us' "
            "| 'ns') with no time zone",
        )


def test_from_epoch_is_a_module_function():
    assert "from_epoch" in kpl.__all__ and callable(kpl.from_epoch)


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("pl dates: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
