"""`expr.dt`, the temporal functions of an `Expr`: `truncate(every)` to the
day, the week or the month, which `LazyFrame.group_by_dynamic` groups by,
`epoch(time_unit)`, and the `total_days()` and `total_seconds()` of a
Duration; the date and time operators (`-` of two Dates or two Datetimes,
`+` and `-` of a `datetime.timedelta`); `from_epoch`; and the parsing of text
that `expr.str.to_date`, `to_datetime` and `strptime` do. The nodes come from
komira/_dates.py; the types are polars 1.44's.

`truncate` is the engine's `date_trunc` (an EXTRACT of the unit
`trunc_day`, `trunc_week` or `trunc_month`), so its value is DuckDB's: the
day, the Monday that starts the ISO week, or the first day of the month, as
polars' `Expr.dt.truncate("1d" | "1w" | "1mo")` gives them. The type is the
input's: a Date stays a Date and a Datetime keeps its unit (DuckDB widens a
date to a timestamp; the day it names is the same). A null stays null.

Only the one-unit spellings are built: a multiple (`"2d"`) or another unit
(`"1h"`, `"1q"`) is refused naming it, as is a duration that is not a str, an
input that is not a Date or a Datetime, and a Datetime with a time zone
(polars truncates it by the local day, which the plan does not compute).

- `a - b` of two Dates is a Duration('us'), of two Datetimes of one unit a
  Duration of that unit; a `datetime.date` beside a Date and a
  `datetime.datetime` beside a Datetime (taking its unit) are literals of the
  same kind. `a + td`, `td + a` and `a - td` move a Date by a whole number of
  days (a Date stays a Date; a part of a day is refused, where polars drops
  it) and a Datetime by a whole number of its unit. Different units, a Date
  beside a Datetime, a Duration in an operator, `*` and anything else with a
  date or a time in it are refused by name, as is a Datetime with a time
  zone.
- `dt.total_days()` and `dt.total_seconds()` of a Duration are Int64, the
  whole days or seconds truncated toward zero, as polars truncates (-0.5 s is
  0); `fractional=True` gives the Float64 length.
- `dt.epoch(time_unit)` of a Date or a Datetime is the count of "ns", "us",
  "ms" or "s" since 1970-01-01, an Int64 rounded toward minus infinity (-0.5 s
  is -1 s), or of whole days ("d"), an Int32.
- `from_epoch(column, time_unit)` reads an integer column as a count since
  1970-01-01: "s", "ms" and "us" give a Datetime('us'), "ns" a Datetime('ns')
  and "d" a Date.
- `str.to_date`, `str.to_datetime` and `str.strptime` read text by a format of
  `%Y %m %d %H %M %S %.f %%` and literal text, or ISO 8601 when the format is
  None; a text that does not match, or names a day or a time that does not
  exist, fails the query under `strict=True` and is null under
  `strict=False`. A null stays null everywhere.
"""

from __future__ import annotations

import builtins
import datetime as _datetime
import re

from komira import _dates
from komira._errors import UnsupportedOperation
from komira._ops import Arith, Cast, ColRef, Extract, Lit, Node

from . import _names

__all__ = ["ExprDateTimeNameSpace", "arith", "from_epoch", "parsed", "strptime_target", "text_to", "truncate_unit"]

# every -> the engine's unit.
_EVERY = {"1d": "trunc_day", "1w": "trunc_week", "1mo": "trunc_month"}
_LISTED = "'1d', '1w' or '1mo'"


def truncate_unit(verb: str, every: object) -> str:
    """The engine's unit of the duration `every`, or the refusal naming it."""
    if not isinstance(every, str):
        raise TypeError(f"{verb}: every must be a duration string such as '1w', not {type(every).__name__}")
    unit = _EVERY.get(every)
    if unit is not None:
        return unit
    multiple = re.fullmatch(r"(\d+)(d|w|mo)", every)
    if multiple is not None:
        raise UnsupportedOperation(
            f"{verb}: every={every!r} is a multiple of a unit, and the plan cuts to one whole day, "
            f"week or month: use {_LISTED}"
        )
    raise UnsupportedOperation(f"{verb}: every={every!r} is not a duration this release truncates to: use {_LISTED}")


def truncated(verb: str, node, scope, unit: str):
    """`node` truncated to `unit`, once its type is known to be a Date or a
    Datetime with no time zone."""
    found = scope.arrow_type(node)
    if found != "date32" and not found.startswith("timestamp"):
        raise TypeError(f"{verb} needs a Date or a Datetime expression, and this one is of type {found}")
    zone = scope.zone(node)
    if zone:
        raise UnsupportedOperation(
            f"{verb} of a Datetime with the time zone {zone} is not supported: polars truncates it by the "
            "local day, which the plan does not compute"
        )
    return Extract(unit, node)


class ExprDateTimeNameSpace:
    """The temporal functions of an `Expr`, as `expr.dt`."""

    __slots__ = ("_expr",)

    def __init__(self, expr) -> None:
        object.__setattr__(self, "_expr", expr)

    def __getattr__(self, name: str):
        raise _names.missing("ExprDateTimeNameSpace", name)

    def __setattr__(self, name: str, value: object) -> None:
        raise AttributeError(f"cannot set the attribute '{name}' of a temporal namespace")

    def truncate(self, every: str) -> object:
        """Each value cut down to the start of its day (`"1d"`), its week from
        Monday (`"1w"`) or its month (`"1mo"`), of the input's type."""
        unit = truncate_unit("dt.truncate", every)
        return self._expr._unary(lambda a, s: truncated("dt.truncate", a, s, unit))

    def epoch(self, time_unit: str = "us") -> object:
        """The count of `time_unit` ("ns", "us", "ms", "s") since 1970-01-01,
        an Int64 rounded toward minus infinity, or of whole days ("d"), an
        Int32, of a Date or a Datetime."""
        if time_unit not in _EPOCH_UNITS:
            raise UnsupportedOperation(f"dt.epoch: time_unit={time_unit!r} is not one of {_EPOCH_LISTED}")
        return self._expr._unary(lambda a, s: _epoch(a, s, time_unit))

    def total_days(self, *, fractional: bool = False) -> object:
        """The whole days of a Duration, an Int64 truncated toward zero; the
        Float64 length in days with `fractional=True`."""
        return self._expr._unary(lambda a, s: _total(a, s, "dt.total_days", _dates.DAY_SECONDS, fractional))

    def total_seconds(self, *, fractional: bool = False) -> object:
        """The whole seconds of a Duration, an Int64 truncated toward zero;
        the Float64 length in seconds with `fractional=True`."""
        return self._expr._unary(lambda a, s: _total(a, s, "dt.total_seconds", 1, fractional))


_EPOCH_UNITS = ("ns", "us", "ms", "s", "d")
_EPOCH_LISTED = "'ns', 'us', 'ms', 's' or 'd'"
_SYMBOL = {"add": "+", "sub": "-", "mul": "*"}


def _polars_type(found: str) -> str:
    """polars' name of an Arrow type, for a message."""
    if found == "date32":
        return "Date"
    for prefix, name in (("timestamp_", "Datetime"), ("duration_", "Duration")):
        if found.startswith(prefix):
            return f"{name}('{found[len(prefix):]}')"
    return found


def _need_temporal(verb: str, node: Node, scope) -> str:
    """The type of a Date or Datetime operand with no time zone, or the refusal."""
    found = scope.arrow_type(node)
    if found != "date32" and not _dates.is_timestamp(found):
        raise TypeError(f"{verb} needs a Date or a Datetime expression, and this one is of type {found}")
    zone = scope.zone(node)
    if zone:
        raise UnsupportedOperation(f"{verb} of a Datetime with the time zone {zone} is not supported")
    return found


def _epoch(node: Node, scope, time_unit: str) -> Node:
    found = _need_temporal("dt.epoch", node, scope)
    if found == "date32":
        if time_unit == "d":
            return Cast(node, "int32")
        return _dates.ticks(node, found, time_unit)
    own = _dates.timestamp_unit(found)
    count = Cast(node, "int64")
    if time_unit == "d":
        return Cast(_dates.floor_div(count, _dates.DAY_SECONDS * _dates.TICKS[own]), "int32")
    if _dates.TICKS[time_unit] >= _dates.TICKS[own]:
        return _dates.ticks(node, found, time_unit)
    return _dates.floor_div(count, _dates.TICKS[own] // _dates.TICKS[time_unit])


def _total(node: Node, scope, verb: str, seconds: int, fractional: object) -> Node:
    if not isinstance(fractional, bool):
        raise TypeError(f"{verb}: fractional must be a bool, not {type(fractional).__name__}")
    found = scope.arrow_type(node)
    unit = _dates.duration_unit(found)
    if unit is None:
        raise TypeError(f"{verb} needs a Duration expression, and this one is of type {found}")
    count = _dates.ticks(node, found, unit)
    per = seconds * _dates.TICKS[unit]
    if fractional:
        return Arith("div", Cast(count, "float64"), Lit(float(per)))
    return _dates.trunc_div(count, per)


# ---- operators ----------------------------------------------------------------


def _literal_kind(node: Node) -> str | None:
    if not isinstance(node, Lit):
        return None
    value = node.value
    if isinstance(value, _datetime.datetime):
        return "datetime"
    if isinstance(value, _datetime.date):
        return "date"
    if isinstance(value, _datetime.timedelta):
        return "timedelta"
    return None


def _operand(node: Node, scope) -> tuple[str | None, str]:
    """(literal kind or None, the type of a non-literal operand, or '')."""
    kind = _literal_kind(node)
    if kind is not None:
        return kind, ""
    return None, scope.arrow_type(node)


def _describe(kind: str | None, found: str) -> str:
    if kind is not None:
        return f"a {kind}"
    name = _polars_type(found)
    return f"{_dates.article(name)} {name}"


def arith(op: str, a: Node, b: Node, scope) -> Node | None:
    """The node of `a <op> b` when either side is a Date, a Datetime, a
    Duration or a date, datetime or timedelta literal; None when neither is,
    for the numeric operators to build."""
    ka, ta = _operand(a, scope)
    kb, tb = _operand(b, scope)
    temporal = [k for k in (ka, kb) if k is not None] + [
        t for t in (ta, tb) if t == "date32" or _dates.is_timestamp(t) or _dates.is_duration(t)
    ]
    if not temporal:
        return None
    for node, kind in ((a, ka), (b, kb)):
        zone = "" if kind is not None else scope.zone(node)
        if zone:
            raise UnsupportedOperation(
                f"{_SYMBOL[op]} of a Datetime with the time zone {zone} is not supported: a komira Datetime "
                "is computed without a time zone"
            )
    refusal = UnsupportedOperation(
        f"{_describe(ka, ta)} {_SYMBOL[op]} {_describe(kb, tb)} is not supported: a Date or a Datetime takes - "
        "of one of its own kind, which gives a Duration, and + or - of a datetime.timedelta"
    )
    if op == "sub":
        if (ka == "date" or ta == "date32") and (kb == "date" or tb == "date32"):
            return _dates.as_duration(Arith("sub", _point(a, ka, "date32", "us"), _point(b, kb, "date32", "us")), "us")
        ua, ub = _dates.timestamp_unit(ta), _dates.timestamp_unit(tb)
        if (ua or ka == "datetime") and (ub or kb == "datetime"):
            if ua and ub and ua != ub:
                raise UnsupportedOperation(
                    f"{_polars_type(ta)} - {_polars_type(tb)} is not supported: the two Datetimes have "
                    "different units; cast one to the other's unit first"
                )
            unit = ua or ub
            difference = Arith("sub", _point(a, ka, ta, unit), _point(b, kb, tb, unit))
            return _dates.as_duration(difference, unit)
    if op in ("add", "sub"):
        moved = _moved(op, a, ka, ta, b, kb)
        if moved is None and op == "add":
            moved = _moved(op, b, kb, tb, a, ka)
        if moved is not None:
            return moved
    raise refusal


def _point(node: Node, kind: str | None, found: str, unit: str) -> Node:
    if kind is not None:
        return Lit(_dates.literal_ticks(node.value, unit, f"a {kind}"))
    return _dates.ticks(node, found, unit)


def _moved(op: str, point: Node, kind: str | None, found: str, delta: Node, dkind: str | None) -> Node | None:
    """`point <op> delta` for a Date or Datetime expression and a timedelta
    literal, else None."""
    if kind is not None or dkind != "timedelta":
        return None
    step = delta.value
    sign = _SYMBOL[op]
    if found == "date32":
        if step % _datetime.timedelta(days=1):
            raise UnsupportedOperation(
                f"Date {sign} {step!r} is not supported: the timedelta is not a whole number of days, and a "
                "Date moves by whole days; cast the Date to a Datetime first"
            )
        return _dates.as_date(Arith(op, Cast(point, "int64"), Lit(step.days)), checked=True)
    unit = _dates.timestamp_unit(found)
    if unit is None:
        return None
    count = Lit(_dates.literal_ticks(step, unit, f"{_polars_type(found)} {sign} timedelta"))
    return _dates.as_timestamp(Arith(op, Cast(point, "int64"), count), unit)


# ---- from_epoch and parsing ---------------------------------------------------


def from_epoch(column, time_unit: str = "s"):
    """The integer `column` (a column name or an `Expr`) read as a count of
    `time_unit` since 1970-01-01: "s", "ms" and "us" give a Datetime('us'),
    "ns" a Datetime('ns') and "d" a Date."""
    from ._expr import Expr, col

    if isinstance(column, builtins.str):
        column = col(column)
    if not isinstance(column, Expr):
        raise UnsupportedOperation(
            f"from_epoch() takes a column name or an Expr, not {_dates.article(type(column).__name__)} {type(column).__name__}: a Series or a list "
            "of values is data in memory, which a plan does not read"
        )
    if time_unit not in _EPOCH_UNITS:
        raise UnsupportedOperation(f"from_epoch: time_unit={time_unit!r} is not one of {_EPOCH_LISTED}")
    return column._unary(lambda a, s: _from_epoch(a, s, time_unit))


def _from_epoch(node: Node, scope, time_unit: str) -> Node:
    found = scope.arrow_type(node)
    count = _dates.widened_integer(node, found)
    if count is None:
        raise TypeError(f"from_epoch needs an integer expression, and this one is of type {found}")
    if time_unit == "d":
        return _dates.as_date(count, checked=True)
    if time_unit == "ns":
        return _dates.as_timestamp(count, "ns")
    factor = _dates.TICKS["us"] // _dates.TICKS[time_unit]
    return _dates.as_timestamp(count if factor == 1 else Arith("mul", count, Lit(factor)), "us")


_DATETIME_UNITS = ("ms", "us", "ns")


def strptime_target(dtype: object) -> tuple[str, str | None]:
    """("date", None) or ("datetime", unit) of the dtype `str.strptime` is
    given: a pyarrow date32 or timestamp of ms, us or ns with no time zone, or
    its pyarrow text ("date32", "date32[day]", "timestamp[us]", ...)."""
    if isinstance(dtype, builtins.str) or type(dtype).__module__.split(".")[0] == "pyarrow":
        text = builtins.str(dtype)
        if text in ("date32", "date32[day]"):
            return "date", None
        unit = re.fullmatch(r"timestamp\[(ms|us|ns)\]", text)
        if unit is not None:
            return "datetime", unit.group(1)
    raise UnsupportedOperation(
        f"str.strptime: the dtype {dtype!r} is not supported: give a pyarrow date32() or timestamp('ms' | 'us' "
        "| 'ns') with no time zone"
    )


def parsed(verb: str, node: Node, scope, fmt, to: str, time_unit: str, strict: object) -> Node:
    """The text expression `node` read by `fmt` as a Date (`to` "date") or a
    Datetime of `time_unit`."""
    if not isinstance(strict, bool):
        raise TypeError(f"{verb}: strict must be a bool, not {type(strict).__name__}")
    found = scope.arrow_type(node)
    if found not in ("string", "large_string"):
        raise TypeError(f"{verb} needs a String expression, and this one is of type {found}")
    if not isinstance(node, ColRef):
        raise UnsupportedOperation(
            f"{verb} reads a column of text, and this is an expression: add it as a column with "
            "with_columns first, then parse that column"
        )
    count = _dates.parse(node, fmt, to="date" if to == "date" else "timestamp", strict=strict, verb=verb, dialect="polars")
    if to == "date":
        return _dates.as_date(count, checked=False)
    if time_unit == "ms":
        return _dates.as_timestamp(_dates.floor_div(count, 1_000), "ms")
    if time_unit == "ns":
        return _dates.as_timestamp(Arith("mul", count, Lit(1_000)), "ns")
    return _dates.as_timestamp(count, "us")


def text_to(verb: str, to: str, fmt, time_unit, time_zone, strict, exact, ambiguous):
    """The lowering `str.to_date`, `str.to_datetime` and `str.strptime` hand
    to `Expr._unary`, after their options are checked: `exact` must be True,
    `time_zone` None and `ambiguous` "raise", which are what a komira Datetime
    without a time zone reads; `time_unit` is "ms", "us" or "ns" for a
    Datetime."""
    if exact is not True:
        raise UnsupportedOperation(f"{verb}: exact={exact!r} is not supported: the format matches the whole text")
    if time_zone is not None:
        raise UnsupportedOperation(f"{verb}: time_zone={time_zone!r} is not supported: a komira Datetime has no time zone")
    if ambiguous != "raise":
        raise UnsupportedOperation(f"{verb}: ambiguous={ambiguous!r} is for a time zone; leave it 'raise'")
    if to == "datetime" and time_unit not in ("ms", "us", "ns"):
        raise UnsupportedOperation(f"{verb}: time_unit={time_unit!r} is not one of 'ms', 'us' or 'ns'")
    return lambda a, s: parsed(verb, a, s, fmt, to, time_unit, strict)
