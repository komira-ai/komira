"""The date functions of komira as a plan, over hand-made fields with no library.

What it holds:
- `a - b` of two Dates is a cast to Duration('us') of the difference of the
  two day counts in microseconds, and of two Datetimes of one unit a cast to
  a Duration of that unit of the difference of their counts (a timestamp of
  no stated unit counts microseconds); a nullable Duration with no DType;
- `dt.total_days()` and `dt.total_seconds()` of a Duration are a nullable
  Int64 CASE (the truncating quotient); with `fractional=True` a Float64
  division;
- `dt.epoch`: of a Date in days, the cast to Int32 that keeps a column that
  is never NULL so; of a Datetime in its own unit, the cast to Int64 that
  keeps its nullability; in a finer unit a product, in a coarser one a CASE
  (the floored quotient), in days an Int32;
- `from_epoch`: "s" and "ms" a product cast to Datetime('us'), "us" and "ns"
  the count itself cast to a Datetime of that unit (keeping its nullability),
  a narrower integer widened to Int64 first, and "d" a Date;
- `str.to_date` and `str.to_datetime` read the column with regular
  expressions and give a nullable Date or Datetime of the unit asked for (a
  format may hold text of several bytes a character, and one with no `%d`
  reads the first of the month), and the frame's plan encodes;
- `describe` spells each as polars does, and each keeps its input's output
  name;
- every refusal by name, with its exact message, code and stage: two
  Datetimes of different units, a Date beside a Datetime on either side, a
  Date plus a Date, a Date plus an Int64, an Int64 minus a Date, a Duration
  plus a Date, a Datetime with a time zone on either side of an operator and
  in `dt.epoch`; `dt.epoch` of another unit (quoted as Python's `repr` quotes
  it) and of a String; `total_days` of a Date; `from_epoch` of another unit
  and of a String, a Boolean, a Datetime, a Duration and a UInt64;
  `to_datetime` of another unit; parsing a number, an expression that is not
  a column, a format with an hour, a minute or a second read as a date (quoted
  as `repr` quotes it), an unknown directive, `%.` without `f`, a lone `%` and
  a directive named twice.
"""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import col, from_epoch
from komira._build import build
from komira._plan import SELECT, Typed, Verb, describe, encode, field, output_name, scalar, verb
from komira.expr import Expr
from komira_error import KomiraError, Stage
from plan_proto.plan import WireField, WireParquetSource, WirePlanEnvelope, WireSchema
from plan_proto.plan_vocabulary import BinaryOp, RegexpOp
from proto_codec import decode_proto


def _fields() -> List[WireField]:
    var f = List[WireField]()
    f.append(field("city", 13, 0, True))
    f.append(field("n", 5, 5, True))
    f.append(field("small", 4, 4, False))
    f.append(field("big", 9, 9, True))
    f.append(field("day", 15, 0, False))
    f.append(field("other", 15, 0, True))
    f.append(field("at", 24, 5, True))
    f.append(field("at2", 24, 5, False))
    f.append(field("sec", 22, 5, True))
    var zoned = field("zoned", 24, 5, True)
    zoned.tz = "UTC"
    f.append(zoned^)
    f.append(field("gap", 36, 0, True))
    f.append(field("gap_s", 34, 0, True))
    f.append(field("flag", 1, 1, True))
    f.append(field("plain", 17, 5, True))
    return f^


def _typed(e: Expr) raises -> Typed:
    return scalar(e, _fields())


def _unsupported(e: Expr, message: String) raises:
    try:
        _ = scalar(e, _fields())
    except err:
        assert_equal(err.code.value(), "EXPRESSION_UNSUPPORTED")
        assert_equal(String(err), message)
        assert_true(err.stage == Stage.BIND)
        return
    raise Error("not refused: " + message)


def _type(t: Typed, arrow: UInt32, dtype: Int, nullable: Bool) raises:
    assert_equal(t.field.arrow_type_id, arrow)
    assert_equal(t.field.dtype_code.value, dtype)
    assert_equal(t.field.nullable, nullable)


def _relabel(t: Typed, arrow: UInt32, dtype: Int) raises:
    """`t` is a cast to the Arrow type `arrow`, computed as `dtype`."""
    assert_equal(t.expr.cast[0].target_arrow_type_id, arrow)
    assert_equal(t.expr.cast[0].target_dtype_code.value, dtype)
    assert_false(t.expr.cast[0].try_cast)


def test_differences_are_durations() raises:
    var dates = _typed(col("day") - col("other"))
    _relabel(dates, 36, 5)
    _type(dates, 36, 0, True)
    ref sub = dates.expr.cast[0].child[0].binary_op[0]
    assert_equal(sub.op.value, BinaryOp.BIN_SUB)
    # Each day count is widened and scaled to microseconds.
    assert_equal(sub.left[0].binary_op[0].op.value, BinaryOp.BIN_MUL)
    assert_equal(sub.left[0].binary_op[0].right[0].literal.value().int_val, 86_400_000_000)
    assert_equal(sub.left[0].binary_op[0].left[0].cast[0].target_arrow_type_id, 5)
    var times = _typed(col("at") - col("at2"))
    _relabel(times, 36, 5)
    _type(times, 36, 0, True)
    ref tsub = times.expr.cast[0].child[0].binary_op[0]
    assert_equal(tsub.left[0].cast[0].child[0].col_ref.value().name, "at")
    assert_equal(tsub.right[0].cast[0].child[0].col_ref.value().name, "at2")
    var seconds = _typed(col("sec") - col("sec"))
    _relabel(seconds, 34, 5)
    # A timestamp of no stated unit counts microseconds.
    var plain = _typed(col("plain") - col("at"))
    _relabel(plain, 36, 5)
    _type(plain, 36, 0, True)


def test_totals() raises:
    var days = _typed(col("gap").dt.total_days())
    _type(days, 5, 5, True)
    assert_equal(len(days.expr.when), 1)
    var seconds = _typed(col("gap_s").dt.total_seconds())
    _type(seconds, 5, 5, True)
    var fractional = _typed((col("at") - col("at2")).dt.total_seconds(fractional=True))
    _type(fractional, 12, 12, True)
    ref div = fractional.expr.binary_op[0]
    assert_equal(div.op.value, BinaryOp.BIN_DIV)
    assert_equal(div.right[0].literal.value().float_val, 1_000_000.0)
    assert_equal(div.left[0].cast[0].target_arrow_type_id, 12)


def test_epoch() raises:
    var day_days = _typed(col("day").dt.epoch("d"))
    _type(day_days, 4, 4, False)
    assert_equal(day_days.expr.cast[0].target_arrow_type_id, 4)
    var day_seconds = _typed(col("day").dt.epoch("s"))
    _type(day_seconds, 5, 5, True)
    assert_equal(day_seconds.expr.binary_op[0].right[0].literal.value().int_val, 86_400)
    var own = _typed(col("at2").dt.epoch())
    _type(own, 5, 5, False)
    assert_equal(own.expr.cast[0].child[0].col_ref.value().name, "at2")
    var finer = _typed(col("at").dt.epoch("ns"))
    _type(finer, 5, 5, True)
    assert_equal(finer.expr.binary_op[0].right[0].literal.value().int_val, 1_000)
    var coarser = _typed(col("at").dt.epoch("ms"))
    _type(coarser, 5, 5, True)
    assert_equal(len(coarser.expr.when), 1)
    var whole_days = _typed(col("at").dt.epoch("d"))
    _type(whole_days, 4, 4, True)


def test_from_epoch() raises:
    var s = _typed(from_epoch("n"))
    _relabel(s, 24, 5)
    _type(s, 24, 5, True)
    assert_equal(s.expr.cast[0].child[0].binary_op[0].right[0].literal.value().int_val, 1_000_000)
    var ms = _typed(from_epoch(col("n"), "ms"))
    assert_equal(ms.expr.cast[0].child[0].binary_op[0].right[0].literal.value().int_val, 1_000)
    var us = _typed(from_epoch("small", "us"))
    _relabel(us, 24, 5)
    _type(us, 24, 5, False)
    assert_equal(us.expr.cast[0].child[0].cast[0].target_arrow_type_id, 5)
    var ns = _typed(from_epoch("n", "ns"))
    _relabel(ns, 25, 5)
    _type(ns, 25, 5, True)
    assert_equal(ns.expr.cast[0].child[0].col_ref.value().name, "n")
    var d = _typed(from_epoch("n", "d"))
    _relabel(d, 15, 4)
    _type(d, 15, 0, True)


def test_parse() raises:
    var day = _typed(col("city").str.to_date("%m/%d/%Y"))
    _relabel(day, 15, 4)
    _type(day, 15, 0, True)
    var iso = _typed(col("city").str.to_datetime())
    _relabel(iso, 24, 5)
    _type(iso, 24, 5, True)
    var ms = _typed(col("city").str.to_datetime("%Y-%m-%dT%H:%M:%S%.f", time_unit=String("ms"), strict=False))
    _relabel(ms, 23, 5)
    var ns = _typed(col("city").str.to_datetime(time_unit=String("ns")))
    _relabel(ns, 25, 5)
    # Text of several bytes a character, last, is matched as it is; with no
    # %d the day is the first of the month.
    var month = _typed(col("city").str.to_date("%Y年%m月"))
    _relabel(month, 15, 4)
    _type(month, 15, 0, True)


def test_the_plan_encodes() raises:
    var src = decode_proto[WireParquetSource](List[UInt8]())
    src.paths.append("/data/t.parquet")
    src.schema = WireSchema(_fields(), List[String](), List[String]())
    var exprs = List[Expr]()
    exprs.append(col("city").str.to_datetime("%d.%m.%Y %H:%M:%S%.f %%"))
    exprs.append((col("at") - col("at2")).dt.total_days().alias("days"))
    exprs.append(from_epoch("n", "d").alias("d"))
    var verbs = List[Verb]()
    verbs.append(verb(SELECT, exprs^))
    var env = decode_proto[WirePlanEnvelope](encode(build(src^, verbs)))
    var fields = env.plan.value().output_schema.value().fields.copy()
    assert_equal(len(fields), 3)
    assert_equal(fields[0].name, "city")
    assert_equal(fields[0].arrow_type_id, 24)
    assert_equal(fields[1].name, "days")
    assert_equal(fields[2].arrow_type_id, 15)


def test_names() raises:
    assert_equal(output_name(from_epoch("n", "ms")), "n")
    assert_equal(output_name(col("at").dt.epoch()), "at")
    assert_equal(describe(from_epoch("n", "ms")), 'from_epoch(col("n"), time_unit="ms")')
    assert_equal(describe(col("at").dt.epoch("s")), 'col("at").dt.epoch(time_unit="s")')
    assert_equal(describe(col("gap").dt.total_seconds(fractional=True)), 'col("gap").dt.total_seconds(fractional=True)')
    assert_equal(describe(col("gap").dt.total_days()), 'col("gap").dt.total_days()')
    assert_equal(describe(col("city").str.to_date()), 'col("city").str.to_date()')
    assert_equal(
        describe(col("city").str.to_datetime("%Y", time_unit=String("ms"), strict=False)),
        'col("city").str.to_datetime("%Y", time_unit="ms", strict=False)',
    )
    assert_equal(describe(col("city").str.to_datetime(time_unit=String("ms"))), 'col("city").str.to_datetime(time_unit="ms")')
    assert_equal(describe(col("city").str.to_date(strict=False)), 'col("city").str.to_date(strict=False)')


def test_operator_refusals() raises:
    _unsupported(
        col("at") - col("sec"),
        "Datetime('us') - Datetime('s') is not supported: the two Datetimes have different units; cast one to the other's unit first",
    )
    _unsupported(
        col("day") - col("at"),
        "a Date - a Datetime('us') is not supported: a Date or a Datetime takes - of one of its own kind, which gives a Duration",
    )
    _unsupported(
        col("day") + col("other"),
        "a Date + a Date is not supported: a Date or a Datetime takes - of one of its own kind, which gives a Duration",
    )
    _unsupported(
        col("day") + col("n"),
        "a Date + an int64 is not supported: a Date or a Datetime takes - of one of its own kind, which gives a Duration",
    )
    _unsupported(
        col("zoned") - col("at"),
        "- of a Datetime with the time zone UTC is not supported: a komira Datetime is computed without a time zone",
    )
    _unsupported(
        col("at") + col("zoned"),
        "+ of a Datetime with the time zone UTC is not supported: a komira Datetime is computed without a time zone",
    )
    _unsupported(
        col("at") - col("day"),
        "a Datetime('us') - a Date is not supported: a Date or a Datetime takes - of one of its own kind, which gives a Duration",
    )
    _unsupported(
        col("gap") + col("day"),
        "a Duration('us') + a Date is not supported: a Date or a Datetime takes - of one of its own kind, which gives a Duration",
    )
    _unsupported(
        col("n") - col("day"),
        "an int64 - a Date is not supported: a Date or a Datetime takes - of one of its own kind, which gives a Duration",
    )


def test_function_refusals() raises:
    _unsupported(col("at").dt.epoch("h"), "dt.epoch: time_unit='h' is not one of 'ns', 'us', 'ms', 's' or 'd'")
    _unsupported(col("city").dt.epoch(), "dt.epoch needs a Date or a Datetime expression, and this one is of type string")
    _unsupported(col("zoned").dt.epoch(), "dt.epoch of a Datetime with the time zone UTC is not supported")
    _unsupported(col("at").dt.epoch("h'"), "dt.epoch: time_unit=\"h'\" is not one of 'ns', 'us', 'ms', 's' or 'd'")
    _unsupported(col("at").dt.epoch("'\""), "dt.epoch: time_unit=''\"' is not one of 'ns', 'us', 'ms', 's' or 'd'")
    _unsupported(col("day").dt.total_days(), "dt.total_days needs a Duration expression, and this one is of type date32")
    _unsupported(from_epoch("n", "h"), "from_epoch: time_unit='h' is not one of 'ns', 'us', 'ms', 's' or 'd'")
    _unsupported(from_epoch("city"), "from_epoch needs an integer expression, and this one is of type string")
    _unsupported(from_epoch("big"), "from_epoch needs an integer expression, and this one is of type uint64")
    _unsupported(from_epoch("flag"), "from_epoch needs an integer expression, and this one is of type bool")
    _unsupported(from_epoch("plain"), "from_epoch needs an integer expression, and this one is of type timestamp")
    _unsupported(from_epoch("at"), "from_epoch needs an integer expression, and this one is of type timestamp_us")
    _unsupported(from_epoch("gap"), "from_epoch needs an integer expression, and this one is of type duration_us")
    _unsupported(
        col("city").str.to_datetime(time_unit=String("s")), "str.to_datetime: time_unit='s' is not one of 'ms', 'us' or 'ns'"
    )
    _unsupported(col("n").str.to_date(), "str.to_date needs a String expression, and this one is of type int64")
    _unsupported(
        col("city").str.to_lowercase().str.to_date(),
        "str.to_date reads a column of text, and this is an expression: add it as a column with with_columns first, then parse that column",
    )
    _unsupported(
        col("city").str.to_date("%Y-%m-%d %H"), "str.to_date reads a date, and the format '%Y-%m-%d %H' names a time of day"
    )
    _unsupported(
        col("city").str.to_date("%Y'%m'%d %H"),
        "str.to_date reads a date, and the format \"%Y'%m'%d %H\" names a time of day",
    )
    _unsupported(
        col("city").str.to_date("%Y'\"%M"), "str.to_date reads a date, and the format '%Y'\"%M' names a time of day"
    )
    _unsupported(col("city").str.to_date("%Y %S"), "str.to_date reads a date, and the format '%Y %S' names a time of day")
    _unsupported(
        col("city").str.to_date("%Y-%j"),
        "str.to_date: the format directive %j is not supported: a format reads %Y, %m, %d, %H, %M, %S, %.f and %%, and other text as it is",
    )
    _unsupported(
        col("city").str.to_datetime("%Y%"),
        "str.to_datetime: the format directive a lone % is not supported: a format reads %Y, %m, %d, %H, %M, %S, %.f and %%, and other text as it is",
    )
    _unsupported(
        col("city").str.to_datetime("%Y%.x"),
        "str.to_datetime: the format directive %. is not supported: a format reads %Y, %m, %d, %H, %M, %S, %.f and %%, and other text as it is",
    )
    _unsupported(col("city").str.to_datetime("%Y %Y"), "str.to_datetime: the format names %Y twice")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
