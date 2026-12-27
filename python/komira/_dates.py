"""Date, timestamp and duration verbs of both skins, built from the plan's
existing nodes.

The engine has no arithmetic over a date, a timestamp or a duration, and no
parse of text into one. It does have the casts between each of them and int64
(a date is a count of days, a timestamp and a duration a count of ticks in
their unit), arithmetic on int64, CASE, comparisons and regular expressions.
Every verb here is those:

- `ticks` reads a date, a timestamp or a duration as an int64 count of ticks
  of one unit since 1970-01-01 (a date: its days times the ticks of a day), and
  `as_timestamp`, `as_duration` and `as_date` label such a count again.
- `floor_div` and `trunc_div` divide by a positive constant. The column
  executor truncates an integer division and the scalar interpreter floors it,
  so each answer corrects the quotient by the sign of the remainder, which
  gives one answer under either rule.
- `guard` refuses a row at run time. The plan has no node that raises, so the
  refusal is a strict cast to BIGINT of a CASE that is '0' for a row that is
  fine and the message for one that is not: the cast of the message fails, and
  the engine's error quotes it. The guard adds 0 to a value it lets through.
- `parse` reads text by a format: one `regexp_extract` per field of the
  format, each cast to int64, the calendar checks (a month of 1 to 12, a day
  the month has, an hour to 23, a minute and a second to 59) and Hinnant's
  days_from_civil with the year moved one 400-year era on, so that every
  division it makes is of a number that is not negative.

The skins (komira/_series.py, komira/_accessors.py, komira/pl/_dt.py) decide
which verb a spelling is and the types of its answer, as pandas and polars
give them; this module builds the nodes.
"""

from __future__ import annotations

import datetime as _dt
import re

from . import _ops
from ._errors import UnsupportedOperation

__all__ = [
    "DAY_SECONDS",
    "TICKS",
    "UNITS",
    "article",
    "as_date",
    "as_duration",
    "as_timestamp",
    "duration_unit",
    "floor_div",
    "guard",
    "is_duration",
    "is_timestamp",
    "literal_ticks",
    "parse",
    "ticks",
    "timestamp_unit",
    "trunc_div",
    "widened_integer",
]

# The ticks of one second in each unit.
TICKS = {"s": 1, "ms": 1_000, "us": 1_000_000, "ns": 1_000_000_000}
UNITS = ("s", "ms", "us", "ns")
DAY_SECONDS = 86_400

_EPOCH = _dt.datetime(1970, 1, 1)
_EPOCH_DAY = _dt.date(1970, 1, 1)
_INT32_MIN, _INT32_MAX = -(1 << 31), (1 << 31) - 1

# The integer types a count is read from, widened to int64 first.
_COUNTS = frozenset({"int8", "int16", "int32", "int64", "uint8", "uint16", "uint32"})


def article(word: str) -> str:
    """ "an" before a type name read with a vowel sound first (int64, Int32,
    object), "a" before any other (date32, uint8, string)."""
    return "an" if word[:1].lower() in ("a", "e", "i", "o") else "a"


def timestamp_unit(dtype: str) -> str | None:
    """The unit of a `timestamp_<unit>` type name, "us" for `timestamp` (the
    plan's TIMESTAMP is microseconds, as DuckDB's is: docs/design/
    query_semantics.md, "Timestamp units"), or None."""
    if dtype == "timestamp":
        return "us"
    return dtype[len("timestamp_") :] if dtype.startswith("timestamp_") else None


def duration_unit(dtype: str) -> str | None:
    """The unit of a `duration_<unit>` type name, or None."""
    return dtype[len("duration_") :] if dtype.startswith("duration_") else None


def is_timestamp(dtype: str) -> bool:
    return timestamp_unit(dtype) is not None


def is_duration(dtype: str) -> bool:
    return duration_unit(dtype) is not None


def widened_integer(node: _ops.Node, dtype: str) -> _ops.Node | None:
    """`node`, an integer column of type `dtype`, as int64, or None when it is
    not an integer the engine widens (a uint64 count can pass int64's range)."""
    if dtype not in _COUNTS:
        return None
    return node if dtype == "int64" else _ops.Cast(node, "int64")


def _scale(node: _ops.Node, factor: int) -> _ops.Node:
    return node if factor == 1 else _ops.Arith("mul", node, _ops.Lit(factor))


def ticks(node: _ops.Node, dtype: str, unit: str) -> _ops.Node:
    """`node`, a date32, a timestamp or a duration, as an int64 count of `unit`
    ticks since 1970-01-01 (a duration: of its length). `unit` is the type's
    own unit or a finer one, so the count is exact."""
    if dtype == "date32":
        return _scale(_ops.Cast(node, "int64"), DAY_SECONDS * TICKS[unit])
    own = timestamp_unit(dtype) or duration_unit(dtype)
    if own is None or TICKS[own] > TICKS[unit]:
        raise ValueError(f"ticks: {dtype} cannot be read exactly in {unit} ticks")
    return _scale(_count(node), TICKS[unit] // TICKS[own])


def _count(node: _ops.Node) -> _ops.Node:
    """A timestamp or a duration as its int64 count of ticks: the count
    itself where `as_timestamp` or `as_duration` made it, so that a plan
    nests no deeper for reading back what it just wrote."""
    if isinstance(node, _ops.Cast) and node.target is None and node.arrow and node.arrow.startswith(("timestamp_", "duration_")):
        return node.child
    return _ops.Cast(node, "int64")


def literal_ticks(value: object, unit: str, verb: str) -> int:
    """A `datetime.date`, `datetime.datetime` or `datetime.timedelta` as the
    count of `unit` ticks a column of that unit holds for it, or the refusal
    when the value is not a whole number of them."""
    if isinstance(value, _dt.datetime):
        if value.tzinfo is not None:
            raise UnsupportedOperation(f"{verb}: a datetime with a time zone is not supported; give a naive one")
        micros = (value - _EPOCH) // _dt.timedelta(microseconds=1)
    elif isinstance(value, _dt.date):
        micros = (value - _EPOCH_DAY).days * DAY_SECONDS * TICKS["us"]
    elif isinstance(value, _dt.timedelta):
        micros = value // _dt.timedelta(microseconds=1)
    else:
        raise TypeError(f"{verb}: a date, a datetime or a timedelta, not {type(value).__name__}")
    if unit == "ns":
        return micros * 1_000
    per = TICKS["us"] // TICKS[unit]
    if micros % per:
        raise UnsupportedOperation(
            f"{verb}: {value!r} is not a whole number of {unit}, the unit of the column; "
            "a column of a finer unit holds it"
        )
    return micros // per


def floor_div(a: _ops.Node, k: int) -> _ops.Node:
    """`a // k` rounded toward minus infinity, for a constant `k` > 0: the
    quotient less one where the remainder is negative, which only the
    truncating executor leaves. NULL stays NULL."""
    q = _ops.Arith("div", a, _ops.Lit(k))
    r = _ops.Arith("mod", a, _ops.Lit(k))
    return _ops.When(((_ops.Compare("lt", r, _ops.Lit(0)), _ops.Arith("sub", q, _ops.Lit(1))),), q)


def trunc_div(a: _ops.Node, k: int) -> _ops.Node:
    """`a / k` rounded toward zero, for a constant `k` > 0: the floor, plus one
    where `a` is negative and not a multiple of `k`. NULL stays NULL."""
    q = floor_div(a, k)
    inexact = _ops.BoolOp(
        "and",
        _ops.Compare("lt", a, _ops.Lit(0)),
        _ops.Compare("ne", _ops.Arith("mul", q, _ops.Lit(k)), a),
    )
    return _ops.When(((inexact, _ops.Arith("add", q, _ops.Lit(1))),), q)


def guard(value: _ops.Node, missing: _ops.Node, ok: _ops.Node, message: str) -> _ops.Node:
    """`value` where `missing` or `ok` holds, and the run-time refusal quoting
    `message` for any other row. `missing` and `ok` are predicates; `value` is
    an int64 count."""
    check = _ops.When(((missing, _ops.Lit("0")), (ok, _ops.Lit("0"))), _ops.Lit(message))
    return _ops.Arith("add", value, _ops.Cast(check, "int64"))


def as_timestamp(count: _ops.Node, unit: str) -> _ops.Node:
    """An int64 count of `unit` ticks since the epoch as a timestamp of `unit`."""
    return _ops.Cast(count, None, arrow=f"timestamp_{unit}")


def as_duration(count: _ops.Node, unit: str) -> _ops.Node:
    """An int64 count of `unit` ticks as a duration of `unit`."""
    return _ops.Cast(count, None, arrow=f"duration_{unit}")


def as_date(days: _ops.Node, *, checked: bool) -> _ops.Node:
    """An int64 count of days since the epoch as a date32. With `checked`, a
    count outside int32, which a date32 cannot hold, is refused at run time
    instead of wrapping into another day."""
    if checked:
        fits = _ops.BoolOp(
            "and",
            _ops.Compare("ge", days, _ops.Lit(_INT32_MIN)),
            _ops.Compare("le", days, _ops.Lit(_INT32_MAX)),
        )
        days = guard(days, _ops.Unary("is_null", days), fits, "date out of range: a date32 holds a day count within int32")
    return _ops.Cast(_ops.Cast(days, "int32"), None, arrow="date32")


# ---- parsing text ---------------------------------------------------------

# The fields a format names, each a token (field, regex of its digits).
_FIELDS = {"%Y": "year", "%m": "month", "%d": "day", "%H": "hour", "%M": "minute", "%S": "second"}
_WIDTH = {"year": "[0-9]{4}"}
_SHORT = "[0-9]{1,2}"
_TWO = "[0-9]{2}"
_DEFAULTS = {"year": 1900, "month": 1, "day": 1, "hour": 0, "minute": 0, "second": 0}
_TIME_FIELDS = frozenset({"hour", "minute", "second"})
_FRACTION_DIGITS = 6
_ISO_TEXT = "ISO 8601 (YYYY-MM-DD, then optionally T or a space and HH:MM:SS[.ffffff])"
_ISO_DATE_TEXT = "ISO 8601 (YYYY-MM-DD)"

# A token is ("lit", regex) for text the format matches as it is, ("field",
# name, regex) for a number, or ("frac", lead) for the 1 to 6 digits of a
# fraction of a second that follow the regex `lead`.


def _directives(dialect: str) -> str:
    fraction = "%f" if dialect == "pandas" else "%.f"
    return f"%Y, %m, %d, %H, %M, %S, {fraction} and %%"


def _format_tokens(fmt: str, dialect: str, verb: str) -> list[tuple]:
    """The tokens of a strftime-style format, or the refusal naming the first
    directive this release does not read."""
    tokens: list[tuple] = []
    seen: set[str] = set()
    i = 0
    while i < len(fmt):
        ch = fmt[i]
        if ch != "%":
            tokens.append(("lit", re.escape(ch)))
            i += 1
            continue
        if dialect == "polars" and fmt.startswith("%.f", i):
            directive, token = "%.f", ("frac", r"\.")
        else:
            directive = fmt[i : i + 2]
            if directive == "%%":
                tokens.append(("lit", "%"))
                i += 2
                continue
            if directive == "%f" and dialect == "pandas":
                token = ("frac", "")
            elif directive in _FIELDS:
                name = _FIELDS[directive]
                token = ("field", name, _WIDTH.get(name, _SHORT))
            else:
                shown = directive if len(directive) == 2 else "a lone %"
                raise UnsupportedOperation(
                    f"{verb}: the format directive {shown} is not supported: a format reads "
                    f"{_directives(dialect)}, and other text as it is"
                )
        if directive in seen:
            raise UnsupportedOperation(f"{verb}: the format names {directive} twice")
        seen.add(directive)
        tokens.append(token)
        i += len(directive)
    return tokens


def _iso_tokens(with_time: bool) -> list[tuple]:
    date = [
        ("field", "year", "[0-9]{4}"),
        ("lit", "-"),
        ("field", "month", _TWO),
        ("lit", "-"),
        ("field", "day", _TWO),
    ]
    if not with_time:
        return date
    return date + [
        ("lit", "(?:[T ]"),
        ("field", "hour", _TWO),
        ("lit", ":"),
        ("field", "minute", _TWO),
        ("lit", ":"),
        ("field", "second", _TWO),
        ("lit", "(?:"),
        ("frac", r"\."),
        ("lit", ")?)?"),
    ]


def _pattern(tokens: list[tuple], capture: str | None = None, digit: int = 0) -> str:
    """The regex of `tokens` with one capturing group: the field `capture`, or
    digit `digit` (1 to 6) of the fraction; none when both are unset."""
    out = []
    for token in tokens:
        if token[0] == "lit":
            out.append(token[1])
        elif token[0] == "field":
            out.append(f"({token[2]})" if token[1] == capture else token[2])
        elif digit:
            before, after = digit - 1, _FRACTION_DIGITS - digit
            out.append(f"{token[1]}[0-9]{{{before}}}([0-9])[0-9]{{0,{after}}}")
        else:
            out.append(f"{token[1]}[0-9]{{1,{_FRACTION_DIGITS}}}")
    return "".join(out)


def _number(child: _ops.Node, pattern: str) -> _ops.Node:
    """The digits group 1 of the anchored `pattern` captures, as an int64;
    NULL where the text does not match or the group took no part."""
    text = _ops.Regexp("extract", child, "^" + pattern + "$", group=1)
    return _ops.Cast(text, "int64", try_cast=True)


def _or_zero(node: _ops.Node) -> _ops.Node:
    return _ops.When(((_ops.Unary("is_null", node), _ops.Lit(0)),), node)


def _outside(node: _ops.Node, low: int, high: int) -> _ops.Node:
    return _ops.BoolOp("or", _ops.Compare("lt", node, _ops.Lit(low)), _ops.Compare("gt", node, _ops.Lit(high)))


def _sum(nodes: list[_ops.Node]) -> _ops.Node:
    """The sum of `nodes` as a balanced tree, so that it nests as the
    logarithm of its length: a plan's records nest only so deep."""
    while len(nodes) > 1:
        pairs = [_ops.Arith("add", a, b) for a, b in zip(nodes[::2], nodes[1::2])]
        nodes = pairs + nodes[len(pairs) * 2 :]
    return nodes[0]


def _mod_is_zero(node: _ops.Node, k: int) -> _ops.Node:
    return _ops.Compare("eq", _ops.Arith("mod", node, _ops.Lit(k)), _ops.Lit(0))


def _not_a_day(year: _ops.Node, month: _ops.Node, day: _ops.Node) -> list[_ops.Node]:
    """The predicates that each find a day the month does not have: before
    the 1st, after the 31st, the 31st of a 30-day month, after February
    29th, and February 29th of a year that is not a leap year."""
    february = _ops.Compare("eq", month, _ops.Lit(2))
    common_year = _ops.BoolOp(
        "or",
        _ops.Compare("ne", _ops.Arith("mod", year, _ops.Lit(4)), _ops.Lit(0)),
        _ops.BoolOp("and", _mod_is_zero(year, 100), _ops.Compare("ne", _ops.Arith("mod", year, _ops.Lit(400)), _ops.Lit(0))),
    )
    return [
        _ops.Compare("lt", day, _ops.Lit(1)),
        _ops.Compare("gt", day, _ops.Lit(31)),
        _ops.BoolOp("and", _ops.is_in(month, (4, 6, 9, 11)), _ops.Compare("gt", day, _ops.Lit(30))),
        _ops.BoolOp("and", february, _ops.Compare("gt", day, _ops.Lit(29))),
        _ops.BoolOp("and", _ops.BoolOp("and", february, _ops.Compare("eq", day, _ops.Lit(29))), common_year),
    ]


def _civil_terms(year: _ops.Node, month: _ops.Node, day: _ops.Node, per_day: int) -> list[_ops.Node]:
    """Terms whose sum is `per_day` times the days since 1970-01-01 of a year
    0 to 9999, a month 1 to 12 and a day 1 to 31: Hinnant's days_from_civil
    on the year plus 400, so that every division is of a number that is not
    negative, less the 146097 days of that era. The year of a date in January
    or February counts from the March before, which `(month + 9) // 12`
    (0 for those two months, 1 for the rest) leaves out."""

    def arith(op: str, a: _ops.Node, k: int) -> _ops.Node:
        return _ops.Arith(op, a, _ops.Lit(k))

    shifted = _ops.Arith("add", arith("add", year, 399), arith("div", arith("add", month, 9), 12))
    era = arith("div", shifted, 400)
    yoe = arith("mod", shifted, 400)
    mp = arith("mod", arith("add", month, 9), 12)
    days = (
        (era, 146_097),
        (yoe, 365),
        (arith("div", yoe, 4), 1),
        (arith("div", yoe, 100), -1),
        (arith("div", arith("add", arith("mul", mp, 153), 2), 5), 1),
        (day, 1),
    )
    return [arith("mul", t, k * per_day) if k * per_day != 1 else t for t, k in days] + [
        _ops.Lit(-(1 + 719_468 + 146_097) * per_day)
    ]


def parse(
    child: _ops.Node,
    fmt: str | None,
    *,
    to: str,
    strict: bool,
    verb: str,
    dialect: str,
) -> _ops.Node:
    """The text column `child` read by `fmt` (None: ISO 8601) as an int64 count:
    days when `to` is "date", microseconds when it is "timestamp", both since
    1970-01-01. With `strict`, a text that does not match or names a day or a
    time that does not exist is refused at run time; without, its row is NULL.
    A NULL text is NULL."""
    if not isinstance(child, _ops.ColRef):
        raise UnsupportedOperation(
            f"{verb} reads a column of text, and this is an expression: assign it as a column first, "
            "then parse that column"
        )
    if fmt is None:
        tokens = _iso_tokens(with_time=to == "timestamp")
        shown = _ISO_TEXT if to == "timestamp" else _ISO_DATE_TEXT
    else:
        if not isinstance(fmt, str):
            raise TypeError(f"{verb}: format must be a str, not {type(fmt).__name__}")
        tokens = _format_tokens(fmt, dialect, verb)
        shown = repr(fmt)
    names = {t[1] for t in tokens if t[0] == "field"}
    has_fraction = any(t[0] == "frac" for t in tokens)
    if to == "date" and (names & _TIME_FIELDS or has_fraction):
        raise UnsupportedOperation(f"{verb} reads a date, and the format {shown} names a time of day")
    value: dict[str, _ops.Node] = {}
    for name, default in _DEFAULTS.items():
        if name in names:
            number = _number(child, _pattern(tokens, capture=name))
            value[name] = _or_zero(number) if name in _TIME_FIELDS else number
        else:
            value[name] = _ops.Lit(default)
    # Each check is an arm of one CASE rather than a term of one AND, so the
    # plan nests only as deep as its deepest check. A check is NULL only
    # where a field did not match, which the first arm has already refused.
    bad = [_ops.Unary("not", _ops.Regexp("full_match", child, _pattern(tokens)))]
    for name, low, high in (("month", 1, 12), ("hour", 0, 23), ("minute", 0, 59), ("second", 0, 59)):
        if name in names:
            bad.append(_outside(value[name], low, high))
    if "day" in names:
        bad.extend(_not_a_day(value["year"], value["month"], value["day"]))
    per_day = DAY_SECONDS * TICKS["us"] if to == "timestamp" else 1
    terms = _civil_terms(value["year"], value["month"], value["day"], per_day)
    if to == "timestamp":
        for name, seconds in (("hour", 3_600), ("minute", 60), ("second", 1)):
            if name in names:
                terms.append(_ops.Arith("mul", value[name], _ops.Lit(seconds * TICKS["us"])))
        if has_fraction:
            for digit in range(1, _FRACTION_DIGITS + 1):
                place = 10 ** (_FRACTION_DIGITS - digit)
                terms.append(_ops.Arith("mul", _or_zero(_number(child, _pattern(tokens, digit=digit))), _ops.Lit(place)))
    count = _sum(terms)
    # A NULL text is NULL even where the format names no field the text
    # gives, so that every field is a default.
    missing, null = _ops.Unary("is_null", child), _ops.Cast(_ops.Lit(None), "int64")
    if strict:
        message = f"{verb}: a value does not match the format {shown}, or names a day or a time that does not exist"
        checked = _ops.Arith("add", count, _ops.Cast(_ops.When(tuple((b, _ops.Lit(message)) for b in bad), _ops.Lit("0")), "int64"))
        return _ops.When(((missing, null),), checked)
    return _ops.When(((missing, null),) + tuple((b, null) for b in bad), count)
