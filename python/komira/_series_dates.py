"""The date and timestamp arithmetic of the pandas-shaped Series, and
`komira.to_datetime`, typed as pandas 3 types them over Arrow columns.

- `a - b` of two dates (a date32 Series or a `datetime.date`) is a duration in
  seconds (pandas: `duration[s]`); of two timestamps it is a duration in the
  timestamps' unit. A `datetime.datetime` beside a timestamp Series takes the
  Series' unit.
- `a + td`, `td + a` and `a - td`, with `td` a `datetime.timedelta`
  (`pandas.Timedelta` is one): a date gives a timestamp in microseconds, as
  pandas does even for whole days; a timestamp keeps its unit.
- `komira.to_datetime(s, unit=...)` of an integer Series is a timestamp of
  that unit holding the same count (pandas keeps the unit; no unit is
  nanoseconds); of a text Series it is the text read by `format` (ISO 8601 when
  None), a timestamp in microseconds.

Everything else with a date, a timestamp, a duration or a timedelta in it is
refused by name: two timestamps of different units, a date beside a datetime,
a timestamp with a time zone, `+` of two dates, `*` and `/`, and arithmetic
on a duration Series (its `.dt.days` and `.dt.total_seconds()` read it). The
nodes come from komira/_dates.py.
"""

from __future__ import annotations

import datetime as _dt

from . import _dates, _ops
from ._errors import UnsupportedOperation

__all__ = ["arith", "involved", "to_datetime"]

_SYMBOL = {"add": "+", "sub": "-", "mul": "*", "div": "/", "mod": "%"}
_HOW = (
    "a date or a timestamp takes - of one of its own kind, which gives a duration, "
    "and + or - of a datetime.timedelta"
)


def _literal_kind(node: _ops.Node) -> str | None:
    if not isinstance(node, _ops.Lit):
        return None
    value = node.value
    if isinstance(value, _dt.datetime):
        return "datetime"
    if isinstance(value, _dt.date):
        return "date"
    if isinstance(value, _dt.timedelta):
        return "timedelta"
    return None


def involved(left: _ops.Node, ltype: str, right: _ops.Node, rtype: str) -> bool:
    """Whether an operator over these operands is one of this module's: either
    side a date, a timestamp, a duration or a date, datetime or timedelta
    literal."""
    for node, dtype in ((left, ltype), (right, rtype)):
        if _literal_kind(node) is not None:
            return True
        if dtype == "date32" or _dates.is_timestamp(dtype) or _dates.is_duration(dtype):
            return True
    return False


def _describe(node: _ops.Node, dtype: str) -> str:
    kind = _literal_kind(node)
    if kind is not None:
        return f"a {kind}"
    return f"{_dates.article(dtype)} {dtype} Series"


def arith(op: str, left: _ops.Node, ltype: str, lzone: str, right: _ops.Node, rtype: str, rzone: str) -> _ops.Node:
    """The node of `left <op> right` for operands `involved` says are this
    module's, or the refusal. The types are the operands' Arrow type names and
    the zones their time zones ('' for none)."""
    if lzone or rzone:
        raise UnsupportedOperation(
            f"arithmetic on a timestamp with the time zone {lzone or rzone} is not supported: "
            "a komira timestamp is computed without a time zone"
        )
    lk, rk = _literal_kind(left), _literal_kind(right)
    refusal = UnsupportedOperation(
        f"{_describe(left, ltype)} {_SYMBOL[op]} {_describe(right, rtype)} is not supported: {_HOW}"
    )
    if op == "sub":
        if (lk == "date" or (not lk and ltype == "date32")) and (rk == "date" or (not rk and rtype == "date32")):
            return _dates.as_duration(_ops.Arith("sub", _seconds_of_date(left, lk), _seconds_of_date(right, rk)), "s")
        # A literal's own type is no unit: it takes the Series' unit.
        lu = None if lk else _dates.timestamp_unit(ltype)
        ru = None if rk else _dates.timestamp_unit(rtype)
        if (lu or lk == "datetime") and (ru or rk == "datetime"):
            if lu and ru and lu != ru:
                raise UnsupportedOperation(
                    f"{ltype} - {rtype} is not supported: the two timestamps have different units; "
                    "subtract timestamps of one unit"
                )
            unit = lu or ru
            verb = f"{ltype if lu else 'datetime'} - {rtype if ru else 'datetime'}"
            difference = _ops.Arith("sub", _point(left, ltype, unit, verb), _point(right, rtype, unit, verb))
            return _dates.as_duration(difference, unit)
    if op in ("add", "sub"):
        shifted = _shifted(op, left, ltype, lk, right, rk)
        if shifted is not None:
            return shifted
        if op == "add":
            shifted = _shifted(op, right, rtype, rk, left, lk)
            if shifted is not None:
                return shifted
    raise refusal


def _seconds_of_date(node: _ops.Node, kind: str | None) -> _ops.Node:
    if kind == "date":
        return _ops.Lit(_dates.literal_ticks(node.value, "s", "date - date"))
    return _dates.ticks(node, "date32", "s")


def _point(node: _ops.Node, dtype: str, unit: str, verb: str) -> _ops.Node:
    """A timestamp operand as int64 ticks of `unit`."""
    if isinstance(node, _ops.Lit):
        return _ops.Lit(_dates.literal_ticks(node.value, unit, verb))
    return _dates.ticks(node, dtype, unit)


def _shifted(
    op: str, point: _ops.Node, ptype: str, pkind: str | None, delta: _ops.Node, dkind: str | None
) -> _ops.Node | None:
    """`point <op> delta` when `point` is a date32 or timestamp Series and
    `delta` a timedelta literal, else None."""
    if dkind != "timedelta" or pkind is not None:
        return None
    if ptype == "date32":
        unit, verb = "us", f"date32 {_SYMBOL[op]} timedelta"
    else:
        unit = _dates.timestamp_unit(ptype)
        if unit is None:
            return None
        verb = f"{ptype} {_SYMBOL[op]} timedelta"
    step = _ops.Lit(_dates.literal_ticks(delta.value, unit, verb))
    return _dates.as_timestamp(_ops.Arith(op, _dates.ticks(point, ptype, unit), step), unit)


# ---- komira.to_datetime ---------------------------------------------------

_UNITS_LISTED = "'s', 'ms', 'us' or 'ns'"


def to_datetime(
    arg,
    errors: str = "raise",
    dayfirst: bool = False,
    yearfirst: bool = False,
    utc: bool = False,
    format: str | None = None,
    exact: object = None,
    unit: str | None = None,
    origin: str = "unix",
    cache: bool = True,
):
    """`arg`, a komira Series of integers or of text, as a timestamp Series,
    with pandas' arguments.

    Integers are a count of `unit` (`"s"`, `"ms"`, `"us"` or `"ns"`, pandas'
    default) since 1970-01-01, and the answer is a timestamp of that unit
    holding the same count. Text is read by `format`, a strptime format of
    `%Y %m %d %H %M %S %f %%` and literal text, or ISO 8601 (`YYYY-MM-DD`, then
    optionally `T` or a space and `HH:MM:SS[.ffffff]`) when `format` is None
    or `"ISO8601"`; the answer is a timestamp in microseconds. A text that
    does not match, or names a day or a time that does not exist, fails the
    query under `errors="raise"` and is missing under `errors="coerce"`. A
    missing value stays missing. A timestamp Series is returned as it is.
    `cache` changes nothing.
    """
    from ._series import Series

    if not isinstance(arg, Series):
        raise TypeError(f"komira.to_datetime() takes a komira Series, not {type(arg).__name__}")
    arg._check_current()
    _check_options(errors, dayfirst, yearfirst, utc, exact, origin)
    dtype = arg._type
    node = arg._node
    if _dates.is_timestamp(dtype):
        return arg._derive(node)
    count = _dates.widened_integer(node, dtype)
    if count is not None:
        if format is not None:
            raise UnsupportedOperation("komira.to_datetime(format=...) reads text, and this Series holds integers")
        chosen = "ns" if unit is None else unit
        if chosen not in _dates.UNITS:
            raise UnsupportedOperation(
                f"komira.to_datetime(unit={unit!r}) is not supported: the unit of a count is {_UNITS_LISTED}"
            )
        return arg._derive(_dates.as_timestamp(count, chosen))
    if dtype in ("string", "large_string"):
        if unit is not None:
            raise UnsupportedOperation(
                f"komira.to_datetime(unit={unit!r}) reads a count, and this Series holds text: give format instead"
            )
        if format == "mixed":
            raise UnsupportedOperation(
                "komira.to_datetime(format='mixed') is not supported: it reads each value by a format of its own; "
                "give one format, or None for ISO 8601"
            )
        fmt = None if format in (None, "ISO8601") else format
        micros = _dates.parse(
            node, fmt, to="timestamp", strict=errors == "raise", verb="to_datetime", dialect="pandas"
        )
        return arg._derive(_dates.as_timestamp(micros, "us"))
    raise UnsupportedOperation(
        f"komira.to_datetime() reads integers (int8 to int64, uint8 to uint32) and text, and this Series is {dtype}"
    )


def _check_options(errors: object, dayfirst: object, yearfirst: object, utc: object, exact: object, origin: object) -> None:
    if errors not in ("raise", "coerce"):
        raise UnsupportedOperation(f"komira.to_datetime(errors={errors!r}) is not supported: give 'raise' or 'coerce'")
    for name, value in (("dayfirst", dayfirst), ("yearfirst", yearfirst), ("utc", utc)):
        if value is not False:
            raise UnsupportedOperation(f"komira.to_datetime({name}={value!r}) is not supported: leave it False")
    if exact not in (None, True):
        raise UnsupportedOperation(
            f"komira.to_datetime(exact={exact!r}) is not supported: the format matches the whole text"
        )
    if origin != "unix":
        raise UnsupportedOperation(
            f"komira.to_datetime(origin={origin!r}) is not supported: counts are from 1970-01-01 ('unix')"
        )
