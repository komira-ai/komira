"""The date functions of komira against libkomira itself, each held to the answer
the pinned DuckDB gave for the same question, committed in
src/tests/conformance/komira_frame_dates_conformance (its README says how the
answers are made). The input tables are that package's Parquet files, staged
at `frame_dates/tables/<table>.parquet`, and the answers at
`frame_dates/answers/<case>.tsv`.

Each test runs a frame and compares every cell, in `k` order, with the
committed answer (a NULL is an empty field; a timestamp is written with the
trailing zeros of its fraction trimmed, as DuckDB writes it; a float is
compared as the number the answer writes), and each column's Arrow type with
polars' type:
- test_differences: `(b - a).dt.total_days()` of two Dates; of two
  Datetimes, `total_days()` and `total_seconds()` truncate toward zero and
  `total_seconds(fractional=True)` is a Float64; a NULL on either side is
  NULL;
- test_epoch: `dt.epoch` in "s", "ms", "us", "ns" and "d" rounds down before
  1970; a Date's epoch in days (Int32) and seconds;
- test_from_epoch: `from_epoch` in every unit, a day count out to 0001-01-01
  and 7849-08-11, and counts before 1970;
- test_to_date_and_to_datetime: ISO 8601 and a `%m/%d/%Y` format (a leap day,
  a fraction of one to six digits, a `T`), and `time_unit="ms"` dropping the
  microseconds;
- test_not_strict: `strict=False` gives NULL for a month 13, a February 30,
  an empty text, a word, an hour 24 and a minute 61, and parses a one-digit
  month;
- test_strict_fails_the_query: the same texts with `strict=True` fail the
  query, and the error quotes the message naming the format;
- test_no_rows: each function over a table with no rows gives no rows, with
  the types it gives over rows.
"""

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from komira import LazyFrame, Result, col, from_epoch, scan_parquet
from komira_error import KomiraError


def _table(name: String) raises -> LazyFrame:
    return scan_parquet("frame_dates/tables/" + name + ".parquet")


def _answer(name: String) raises -> List[List[String]]:
    """The committed answer of `name`: its header row, then its rows."""
    var text: String
    with open("frame_dates/answers/" + name + ".tsv", "r") as f:
        text = f.read()
    var rows = List[List[String]]()
    var lines = text.split("\n")
    for i in range(len(lines) - 1):
        var row = List[String]()
        for cell in lines[i].split("\t"):
            row.append(String(cell))
        rows.append(row^)
    return rows^


def _pad(n: Int, width: Int) -> String:
    var s = String(n)
    while s.byte_length() < width:
        s = "0" + s.copy()
    return s^


def _date(days: Int) -> String:
    """The date `days` after 1970-01-01, as YYYY-MM-DD (Hinnant's
    civil_from_days)."""
    var z = days + 719468
    var era = z // 146097
    var doe = z - era * 146097
    var yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
    var y = yoe + era * 400
    var doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
    var mp = (5 * doy + 2) // 153
    var d = doy - (153 * mp + 2) // 5 + 1
    var m = mp + 3 if mp < 10 else mp - 9
    if m <= 2:
        y += 1
    return _pad(y, 4) + "-" + _pad(m, 2) + "-" + _pad(d, 2)


def _timestamp(ticks: Int, per_second: Int, width: Int) -> String:
    var seconds = ticks // per_second
    var part = ticks - seconds * per_second
    var days = seconds // 86400
    var of_day = seconds - days * 86400
    var text = _date(days) + " " + _pad(of_day // 3600, 2) + ":" + _pad(of_day // 60 % 60, 2) + ":" + _pad(of_day % 60, 2)
    if part != 0:
        var digits = _pad(part, width)
        while digits.endswith("0"):
            var shorter = String(digits[byte = 0 : digits.byte_length() - 1])
            digits = shorter^
        text += "." + digits
    return text^


def _cell(result: Result, c: Int, r: Int) raises -> String:
    """Cell (c, r) of `result` as DuckDB's TSV writes it ("" for a NULL)."""
    ref table = result.table()
    var row = r
    for i in range(table.num_chunks()):
        ref batch = table.chunk(i)
        if row >= batch.num_rows():
            row -= batch.num_rows()
            continue
        ref column = batch.column_at(c)
        if column.is_null_at(row):
            return ""
        var at = batch.schema.field_arrow_type(c)
        if at == ArrowType.INT64:
            return String(Int(batch.column_as_primitive_int64(c).get(row)))
        if at == ArrowType.INT32:
            return String(Int(batch.column_as_primitive_int32(c).get(row)))
        if at == ArrowType.FLOAT64:
            return String(batch.column_as_primitive_float64(c).get(row))
        if at == ArrowType.DATE32:
            return _date(Int(column.as_primitive[DType.int32]().get(row)))
        var ticks = Int(column.as_primitive[DType.int64]().get(row))
        if at == ArrowType.TIMESTAMP_S:
            return _timestamp(ticks, 1, 0)
        if at == ArrowType.TIMESTAMP_MS:
            return _timestamp(ticks, 1_000, 3)
        if at == ArrowType.TIMESTAMP_US or at == ArrowType.TIMESTAMP:
            return _timestamp(ticks, 1_000_000, 6)
        if at == ArrowType.TIMESTAMP_NS:
            return _timestamp(ticks, 1_000_000_000, 9)
        raise Error("a cell of Arrow type " + String(Int(at.type_id)) + " is not read here")
    raise Error("row " + String(r) + " is past the end")


def _check(result: Result, name: String, types: List[ArrowType]) raises:
    """`result` (sorted by `k`, its columns those of the answer's header)
    equals the committed answer of `name`, and its columns after `k` have
    `types`."""
    var expected = _answer(name)
    var names = result.column_names()
    assert_equal(len(names), len(expected[0]))
    for c in range(len(names)):
        assert_equal(names[c], expected[0][c])
    ref schema = result.table().schema()
    for c in range(len(types)):
        assert_true(schema.field_arrow_type(c + 1) == types[c], name + ": the type of " + names[c + 1])
    assert_equal(result.num_rows(), len(expected) - 1)
    for r in range(result.num_rows()):
        for c in range(len(names)):
            var want = expected[r + 1][c]
            var got = _cell(result, c, r)
            if schema.field_arrow_type(c) == ArrowType.FLOAT64 and want != "" and got != "":
                assert_equal(atof(got), atof(want), name + " row " + String(r) + " " + names[c])
            else:
                assert_equal(got, want, name + " row " + String(r) + " " + names[c])


def test_differences() raises:
    var dates = _table("dates")
    var days = dates.select(col("k"), (col("b") - col("a")).dt.total_days().alias("total_days")).sort("k").collect()
    _check(days, "pl_date_sub_total_days", [ArrowType.INT64])
    var gap = col("tb") - col("ta")
    var totals = (
        dates.select(
            col("k"),
            gap.dt.total_days().alias("total_days"),
            gap.dt.total_seconds().alias("total_seconds"),
            gap.dt.total_seconds(fractional=True).alias("total_seconds_fractional"),
        )
        .sort("k")
        .collect()
    )
    _check(totals, "pl_ts_sub_total", [ArrowType.INT64, ArrowType.INT64, ArrowType.FLOAT64])


def test_epoch() raises:
    var result = (
        _table("dates")
        .select(
            col("k"),
            col("ta").dt.epoch("s").alias("s"),
            col("ta").dt.epoch("ms").alias("ms"),
            col("ta").dt.epoch().alias("us"),
            col("ta").dt.epoch("ns").alias("ns"),
            col("ta").dt.epoch("d").alias("d"),
            col("a").dt.epoch("d").alias("a_d"),
            col("a").dt.epoch("s").alias("a_s"),
        )
        .sort("k")
        .collect()
    )
    _check(
        result,
        "pl_epoch",
        [ArrowType.INT64, ArrowType.INT64, ArrowType.INT64, ArrowType.INT64, ArrowType.INT32, ArrowType.INT32, ArrowType.INT64],
    )


def test_from_epoch() raises:
    var result = (
        _table("dates")
        .select(
            col("k"),
            from_epoch("s").alias("s"),
            from_epoch(col("ms"), "ms").alias("ms"),
            from_epoch("ms", "us").alias("us"),
            from_epoch("ms", "ns").alias("ns"),
            from_epoch("d", "d").alias("d"),
        )
        .sort("k")
        .collect()
    )
    _check(
        result,
        "pl_from_epoch",
        [ArrowType.TIMESTAMP_US, ArrowType.TIMESTAMP_US, ArrowType.TIMESTAMP_US, ArrowType.TIMESTAMP_NS, ArrowType.DATE32],
    )


def test_to_date_and_to_datetime() raises:
    var texts = _table("texts")
    var dates = (
        texts.select(col("k"), col("day").str.to_date().alias("day"), col("us").str.to_date("%m/%d/%Y").alias("us"))
        .sort("k")
        .collect()
    )
    _check(dates, "pl_to_date", [ArrowType.DATE32, ArrowType.DATE32])
    var times = (
        texts.select(
            col("k"),
            col("us").str.to_datetime("%m/%d/%Y").alias("us"),
            col("iso").str.to_datetime().alias("iso"),
            col("iso").str.to_datetime(time_unit=String("ms")).alias("iso_ms"),
        )
        .sort("k")
        .collect()
    )
    _check(times, "pl_to_datetime", [ArrowType.TIMESTAMP_US, ArrowType.TIMESTAMP_US, ArrowType.TIMESTAMP_MS])


def test_not_strict() raises:
    var result = (
        _table("bad")
        .select(
            col("k"),
            col("us").str.to_datetime("%m/%d/%Y", strict=False).alias("us"),
            col("iso").str.to_datetime(strict=False).alias("iso"),
        )
        .sort("k")
        .collect()
    )
    _check(result, "pl_strict_false", [ArrowType.TIMESTAMP_US, ArrowType.TIMESTAMP_US])


def _fails(frame: LazyFrame, text: String) raises:
    try:
        _ = frame.collect()
    except e:
        assert_true(text in String(e), String(e))
        return
    raise Error("the query ran: " + text)


def test_strict_fails_the_query() raises:
    var bad = _table("bad")
    _fails(
        bad.select(col("k"), col("us").str.to_date("%m/%d/%Y").alias("us")),
        "str.to_date: a value does not match the format '%m/%d/%Y', or names a day or a time that does not exist",
    )
    _fails(
        bad.select(col("k"), col("iso").str.to_datetime().alias("iso")),
        "str.to_datetime: a value does not match the format ISO 8601 (YYYY-MM-DD, then optionally T or a space and "
        + "HH:MM:SS[.ffffff]), or names a day or a time that does not exist",
    )


def test_no_rows() raises:
    var result = (
        _table("empty")
        .select(
            col("k"),
            (col("b") - col("a")).dt.total_days().alias("total_days"),
            col("ta").dt.epoch("s").alias("epoch"),
            from_epoch("d", "d").alias("d"),
        )
        .collect()
    )
    assert_equal(result.num_rows(), 0)
    ref schema = result.table().schema()
    assert_true(schema.field_arrow_type(1) == ArrowType.INT64)
    assert_true(schema.field_arrow_type(2) == ArrowType.INT64)
    assert_true(schema.field_arrow_type(3) == ArrowType.DATE32)
    var parsed = _table("empty_texts").select(col("k"), col("day").str.to_date().alias("day")).collect()
    assert_equal(parsed.num_rows(), 0)
    assert_true(parsed.table().schema().field_arrow_type(1) == ArrowType.DATE32)
    # The committed answer of a table with no rows: the header alone.
    assert_equal(len(_answer("empty")), 1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
