"""The date and time functions of an Expr, as komira's Python frames build
them (python/komira/pl/_dt.py), from the nodes of `_dates`, with polars'
types and their refusals.

- `a - b` of two Dates is a Duration('us'), of two Datetimes of one unit a
  Duration of that unit. Two Datetimes of different units, a Date beside a
  Datetime, `+` or `*` with a date or a time in it, and a Datetime with a
  time zone are refused by name. (The Mojo frame has no timedelta value, so
  nothing moves a date by a length.)
- `dt.total_days()` and `dt.total_seconds()` of a Duration are Int64, the
  whole days or seconds truncated toward zero (-0.5 s is 0);
  `fractional=True` gives the Float64 length.
- `dt.epoch(time_unit)` of a Date or a Datetime is the count of "ns", "us",
  "ms" or "s" since 1970-01-01, an Int64 rounded toward minus infinity (-0.5 s
  is -1 s), or of whole days ("d"), an Int32.
- `from_epoch(column, time_unit)` reads an integer as a count since
  1970-01-01: "s", "ms" and "us" give a Datetime('us'), "ns" a
  Datetime('ns') and "d" a Date (a count outside Int32 fails the query).
- `str.to_date(format)` and `str.to_datetime(format, time_unit)` read a
  String column by `%Y %m %d %H %M %S %.f %%` and literal text, or ISO 8601
  when the format is None; a text that does not match, or names a day or a
  time that does not exist, fails the query under `strict=True` and is NULL
  under `strict=False`. A NULL stays NULL everywhere.

Every refusal is EXPRESSION_UNSUPPORTED at stage BIND, with komira.pl's
message; the refusal of an operator leaves out its timedelta clause, as
Mojo has no timedelta.
"""

from komira_error import KomiraError
from plan_proto.plan import WireExpr, WireField
from plan_proto.plan_vocabulary import BinaryOp

from ._dates import (
    DAY_SECONDS,
    as_date,
    as_duration,
    as_timestamp,
    duration_arrow,
    float_lit,
    floor_div,
    op,
    op_k,
    parse,
    scale,
    ticks_per_second,
    timestamp_arrow,
    trunc_div,
)
from ._plan import Typed, cast_to, field, scalar
from ._types import (
    ARROW_DATE32,
    ARROW_DURATION_S,
    ARROW_FLOAT64,
    ARROW_INT32,
    ARROW_INT64,
    ARROW_TIMESTAMP,
    ARROW_TIMESTAMP_S,
    arrow_name,
    is_duration,
    is_string,
    is_timestamp,
    unsupported,
)
from .expr import Expr, _COL, _EPOCH, _FROM_EPOCH, _PARSE, _TOTAL

comptime _EPOCH_LISTED = "'ns', 'us', 'ms', 's' or 'd'"


def is_temporal(arrow: UInt32) -> Bool:
    """Whether `arrow` is a Date, a Datetime or a Duration."""
    return arrow == ARROW_DATE32 or is_timestamp(arrow) or is_duration(arrow)


def is_temporal_fn(e: Expr) -> Bool:
    """Whether `e` is one of this module's functions."""
    return e._kind == _EPOCH or e._kind == _TOTAL or e._kind == _FROM_EPOCH or e._kind == _PARSE


def _quoted(s: String) -> String:
    if "'" in s and '"' not in s:
        return '"' + s + '"'
    return "'" + s + "'"


def _units(arrow: UInt32, first: UInt32) -> String:
    var units: List[String] = ["s", "ms", "us", "ns"]
    return units[Int(arrow - first)]


def timestamp_unit(arrow: UInt32) -> String:
    """The unit of a Datetime ("us" for a timestamp of no stated unit), or ""."""
    if arrow == ARROW_TIMESTAMP:
        return "us"
    if is_timestamp(arrow):
        return _units(arrow, ARROW_TIMESTAMP_S)
    return ""


def duration_unit(arrow: UInt32) -> String:
    """The unit of a Duration, or ""."""
    if is_duration(arrow):
        return _units(arrow, ARROW_DURATION_S)
    return ""


def polars_type(arrow: UInt32) -> String:
    """polars' name of an Arrow type, for a message."""
    if arrow == ARROW_DATE32:
        return "Date"
    if is_timestamp(arrow):
        return "Datetime('" + timestamp_unit(arrow) + "')"
    if is_duration(arrow):
        return "Duration('" + duration_unit(arrow) + "')"
    return arrow_name(arrow)


def _out(var e: WireExpr, name: String, arrow: UInt32, nullable: Bool) -> Typed:
    """`e` with the field the engine gives it: a numeric type's DType is its
    Arrow type id, a Datetime's Int64, and a Date's and a Duration's none."""
    var dtype = Int(arrow) if arrow <= ARROW_FLOAT64 else (Int(ARROW_INT64) if is_timestamp(arrow) else 0)
    return Typed(e^, field(name, arrow, dtype, nullable))


def _epoch_unit(verb: String, unit: String) raises KomiraError:
    if unit != "ns" and unit != "us" and unit != "ms" and unit != "s" and unit != "d":
        raise unsupported(verb + ": time_unit=" + _quoted(unit) + " is not one of " + _EPOCH_LISTED)


# --- dt.epoch, dt.total_days, dt.total_seconds ----------------------------------


def _epoch(e: Expr, fields: List[WireField]) raises KomiraError -> Typed:
    var unit = e._text
    _epoch_unit("dt.epoch", unit)
    var child = scalar(e._args[0], fields)
    var found = child.field.arrow_type_id
    if found != ARROW_DATE32 and not is_timestamp(found):
        raise unsupported("dt.epoch needs a Date or a Datetime expression, and this one is of type " + arrow_name(found))
    if child.field.tz != "":
        raise unsupported("dt.epoch of a Datetime with the time zone " + child.field.tz + " is not supported")
    var name = child.field.name
    if found == ARROW_DATE32:
        if unit == "d":
            return _out(cast_to(child.expr.copy(), ARROW_INT32), name, ARROW_INT32, child.field.nullable)
        var days = cast_to(child.expr.copy(), ARROW_INT64)
        return _out(scale(days^, DAY_SECONDS * ticks_per_second(unit)), "expr", ARROW_INT64, True)
    var own = timestamp_unit(found)
    var count = cast_to(child.expr.copy(), ARROW_INT64)
    if unit == "d":
        var days = floor_div(count, DAY_SECONDS * ticks_per_second(own))
        return _out(cast_to(days^, ARROW_INT32), "case", ARROW_INT32, True)
    if ticks_per_second(unit) >= ticks_per_second(own):
        var factor = ticks_per_second(unit) // ticks_per_second(own)
        if factor == 1:
            return _out(count^, name, ARROW_INT64, child.field.nullable)
        return _out(scale(count^, factor), "expr", ARROW_INT64, True)
    return _out(floor_div(count, ticks_per_second(own) // ticks_per_second(unit)), "case", ARROW_INT64, True)


def _total(e: Expr, fields: List[WireField]) raises KomiraError -> Typed:
    var verb = String("dt.total_days") if e._op == 0 else String("dt.total_seconds")
    var seconds = DAY_SECONDS if e._op == 0 else Int64(1)
    var child = scalar(e._args[0], fields)
    var found = child.field.arrow_type_id
    var unit = duration_unit(found)
    if unit == "":
        raise unsupported(verb + " needs a Duration expression, and this one is of type " + arrow_name(found))
    var count = cast_to(child.expr.copy(), ARROW_INT64)
    var per = seconds * ticks_per_second(unit)
    if e._bool:
        var length = op(BinaryOp.BIN_DIV, cast_to(count^, ARROW_FLOAT64), float_lit(Float64(per)))
        return _out(length^, "expr", ARROW_FLOAT64, True)
    return _out(trunc_div(count, per), "case", ARROW_INT64, True)


# --- from_epoch and parsing -------------------------------------------------------


def _from_epoch(e: Expr, fields: List[WireField]) raises KomiraError -> Typed:
    var unit = e._text
    _epoch_unit("from_epoch", unit)
    var child = scalar(e._args[0], fields)
    var found = child.field.arrow_type_id
    # int8, int16, int32, int64, uint8, uint16 and uint32: a uint64 count can
    # pass Int64's range.
    if found < 2 or found > 8:
        raise unsupported("from_epoch needs an integer expression, and this one is of type " + arrow_name(found))
    var name = child.field.name
    var count = child.expr.copy() if found == ARROW_INT64 else cast_to(child.expr.copy(), ARROW_INT64)
    var nullable = child.field.nullable
    if unit == "d":
        return _out(as_date(count^, True), "expr", ARROW_DATE32, True)
    if unit == "ns":
        return _out(as_timestamp(count^, "ns"), name, timestamp_arrow("ns"), nullable)
    var factor = ticks_per_second("us") // ticks_per_second(unit)
    if factor == 1:
        return _out(as_timestamp(count^, "us"), name, timestamp_arrow("us"), nullable)
    return _out(as_timestamp(scale(count^, factor), "us"), "expr", timestamp_arrow("us"), True)


def _parsed(e: Expr, fields: List[WireField]) raises KomiraError -> Typed:
    var to_date = e._op == 0
    var verb = String("str.to_date") if to_date else String("str.to_datetime")
    var unit = e._text
    if not to_date and unit != "ms" and unit != "us" and unit != "ns":
        raise unsupported(verb + ": time_unit=" + _quoted(unit) + " is not one of 'ms', 'us' or 'ns'")
    var child = scalar(e._args[0], fields)
    var found = child.field.arrow_type_id
    if not is_string(found):
        raise unsupported(verb + " needs a String expression, and this one is of type " + arrow_name(found))
    if e._args[0]._kind != _COL:
        raise unsupported(
            verb + " reads a column of text, and this is an expression: add it as a column with "
            + "with_columns first, then parse that column"
        )
    var fmt = Optional[String](None)
    if len(e._args) > 1:
        fmt = Optional[String](e._args[1]._text)
    var count = parse(child.expr, fmt, to_date, e._bool, verb)
    if to_date:
        return _out(as_date(count^, False), "expr", ARROW_DATE32, True)
    if unit == "ms":
        return _out(as_timestamp(floor_div(count, 1_000), "ms"), "case", timestamp_arrow("ms"), True)
    if unit == "ns":
        return _out(as_timestamp(op_k(BinaryOp.BIN_MUL, count^, 1_000), "ns"), "expr", timestamp_arrow("ns"), True)
    return _out(as_timestamp(count^, "us"), "expr", timestamp_arrow("us"), True)


def temporal_fn(e: Expr, fields: List[WireField]) raises KomiraError -> Typed:
    """The function `e` (`is_temporal_fn`) over the columns `fields`."""
    if e._kind == _EPOCH:
        return _epoch(e, fields)
    if e._kind == _TOTAL:
        return _total(e, fields)
    if e._kind == _FROM_EPOCH:
        return _from_epoch(e, fields)
    return _parsed(e, fields)


# --- operators ---------------------------------------------------------------------


def _symbol(op_code: Int) -> String:
    if op_code == BinaryOp.BIN_ADD:
        return "+"
    if op_code == BinaryOp.BIN_SUB:
        return "-"
    return "*"


def _a(name: String) -> String:
    """`name` after its indefinite article."""
    var first = String(name[byte=0:1]).lower()
    if first == "a" or first == "e" or first == "i" or first == "o":
        return "an " + name
    return "a " + name


def temporal_arith(op_code: Int, left: Typed, right: Typed) raises KomiraError -> Typed:
    """`left + right` or `left - right` where either side is a Date, a
    Datetime or a Duration: the difference of two Dates or of two Datetimes of one unit, or
    the refusal naming the two types."""
    var sym = _symbol(op_code)
    if left.field.tz != "" or right.field.tz != "":
        var zone = left.field.tz if left.field.tz != "" else right.field.tz
        raise unsupported(
            sym + " of a Datetime with the time zone " + zone + " is not supported: a komira Datetime "
            + "is computed without a time zone"
        )
    var ta = left.field.arrow_type_id
    var tb = right.field.arrow_type_id
    if op_code == BinaryOp.BIN_SUB:
        if ta == ARROW_DATE32 and tb == ARROW_DATE32:
            var day: Int64 = DAY_SECONDS * ticks_per_second("us")
            var a = scale(cast_to(left.expr.copy(), ARROW_INT64), day)
            var b = scale(cast_to(right.expr.copy(), ARROW_INT64), day)
            return _out(as_duration(op(BinaryOp.BIN_SUB, a^, b^), "us"), "expr", duration_arrow("us"), True)
        var ua = timestamp_unit(ta)
        var ub = timestamp_unit(tb)
        if ua != "" and ub != "":
            if ua != ub:
                raise unsupported(
                    polars_type(ta) + " - " + polars_type(tb) + " is not supported: the two Datetimes have "
                    + "different units; cast one to the other's unit first"
                )
            var a = cast_to(left.expr.copy(), ARROW_INT64)
            var b = cast_to(right.expr.copy(), ARROW_INT64)
            return _out(as_duration(op(BinaryOp.BIN_SUB, a^, b^), ua), "expr", duration_arrow(ua), True)
    raise unsupported(
        _a(polars_type(ta)) + " " + sym + " " + _a(polars_type(tb)) + " is not supported: a Date or a Datetime "
        + "takes - of one of its own kind, which gives a Duration"
    )
