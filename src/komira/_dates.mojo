"""The plan nodes of the date and time functions of an Expr, as komira's
Python frames build them (python/komira/_dates.py).

The engine has no arithmetic over a date, a timestamp or a duration, and no
parse of text into one. It has the casts between each of them and int64 (a
date is a count of days, a timestamp and a duration a count of ticks of their
unit), arithmetic on int64, CASE, comparisons and regular expressions. Every
function here is those:

- `ticks` reads a date, a timestamp or a duration as an int64 count of ticks
  of one unit, and `as_timestamp`, `as_duration` and `as_date` label such a
  count again (a cast that carries the Arrow type).
- `floor_div` and `trunc_div` divide by a positive constant. The column
  executor truncates an integer division and the scalar interpreter floors
  it, so each corrects the quotient by the sign of the remainder, which gives
  one answer under either rule.
- `guard` refuses a row at run time: the plan has no node that raises, so the
  refusal is a strict cast to Int64 of a CASE that is '0' for a row that is
  fine and the message for one that is not; the cast of the message fails and
  the engine's error quotes it.
- `parse` reads text by a format: one `regexp_extract` per field, each cast
  to Int64, the calendar checks (a month of 1 to 12, a day the month has, an
  hour to 23, a minute and a second to 59) and Hinnant's days_from_civil with
  the year moved one 400-year era on, so every division it makes is of a
  number that is not negative.
"""

from komira_error import KomiraError
from plan_proto.plan import WireCast, WireExpr, WireRegexp, WireWhen, WireWhenCase
from plan_proto.plan_vocabulary import BinaryOp, DTypeCode, RegexpOp, ScalarKind, UnaryOp

from ._plan import _binary, _expr, _literal, _scalar, _unary, cast_to
from ._types import ARROW_DATE32, ARROW_INT32, ARROW_INT64, unsupported

comptime DAY_SECONDS: Int64 = 86_400
comptime _INT32_MIN: Int64 = -(1 << 31)
comptime _INT32_MAX: Int64 = (1 << 31) - 1
comptime _FRACTION_DIGITS = 6
comptime ISO_TEXT = "ISO 8601 (YYYY-MM-DD, then optionally T or a space and HH:MM:SS[.ffffff])"
comptime ISO_DATE_TEXT = "ISO 8601 (YYYY-MM-DD)"
comptime _DIRECTIVES = "%Y, %m, %d, %H, %M, %S, %.f and %%"


# --- units ---------------------------------------------------------------------


def ticks_per_second(unit: String) -> Int64:
    """The ticks of one second in the unit "s", "ms", "us" or "ns"."""
    if unit == "s":
        return 1
    if unit == "ms":
        return 1_000
    if unit == "us":
        return 1_000_000
    return 1_000_000_000


# --- nodes ---------------------------------------------------------------------


def int_lit(v: Int64) -> WireExpr:
    return _literal(_scalar(ScalarKind.SCALAR_KIND_DTYPE, DTypeCode._DT_INT64, v, 0, "", False))


def float_lit(v: Float64) -> WireExpr:
    return _literal(_scalar(ScalarKind.SCALAR_KIND_DTYPE, DTypeCode._DT_FLOAT64, 0, v, "", False))


def text_lit(s: String) -> WireExpr:
    return _literal(_scalar(ScalarKind.SCALAR_KIND_STRING, 0, 0, 0, s, False))


def null_int() -> WireExpr:
    """A NULL of Int64."""
    var s = _scalar(ScalarKind.SCALAR_KIND_DTYPE, 0, 0, 0, "", False)
    s.null_dtype_code = DTypeCode(DTypeCode._DT_INT64)
    return _literal(s^)


def op(code: Int, var a: WireExpr, var b: WireExpr) -> WireExpr:
    return _binary(code, a^, b^)


def op_k(code: Int, var a: WireExpr, k: Int64) -> WireExpr:
    """`a <code> k` for an Int64 constant `k`."""
    return _binary(code, a^, int_lit(k))


def when(conditions: List[WireExpr], results: List[WireExpr], var default: WireExpr) -> WireExpr:
    """CASE WHEN conditions[i] THEN results[i] ... ELSE default END."""
    var cases = List[WireWhenCase]()
    for i in range(len(conditions)):
        var c = List[WireExpr]()
        c.append(conditions[i].copy())
        var r = List[WireExpr]()
        r.append(results[i].copy())
        cases.append(WireWhenCase(c^, r^))
    var d = List[WireExpr]()
    d.append(default^)
    var e = _expr(10)
    e.when.append(WireWhen(cases^, d^))
    return e^


def when1(var condition: WireExpr, var result: WireExpr, var default: WireExpr) -> WireExpr:
    var c = List[WireExpr]()
    c.append(condition^)
    var r = List[WireExpr]()
    r.append(result^)
    return when(c, r, default^)


def is_null(var child: WireExpr) -> WireExpr:
    return _unary(UnaryOp.UN_IS_NULL, child^)


def relabel(var child: WireExpr, arrow: UInt32, dtype: Int) -> WireExpr:
    """`child` cast to the Arrow type `arrow`, which the engine computes as the
    DType `dtype`: a date is int32, a timestamp and a duration int64."""
    var e = _expr(8)
    var c = List[WireExpr]()
    c.append(child^)
    e.cast.append(WireCast(c^, DTypeCode(dtype), arrow, 0, 0, False))
    return e^


def regexp(op_code: Int, var child: WireExpr, pattern: String, group: Int64) -> WireExpr:
    var e = _expr(17)
    var c = List[WireExpr]()
    c.append(child^)
    e.regexp.append(WireRegexp(RegexpOp(op_code), c^, pattern, "", "", group, ""))
    return e^


def scale(var node: WireExpr, factor: Int64) -> WireExpr:
    if factor == 1:
        return node^
    return op_k(BinaryOp.BIN_MUL, node^, factor)


def floor_div(a: WireExpr, k: Int64) -> WireExpr:
    """`a // k` rounded toward minus infinity, for a constant `k` > 0: the
    quotient less one where the remainder is negative. NULL stays NULL."""
    var q = op_k(BinaryOp.BIN_DIV, a.copy(), k)
    var r = op_k(BinaryOp.BIN_MOD, a.copy(), k)
    return when1(op_k(BinaryOp.BIN_LT, r^, 0), op_k(BinaryOp.BIN_SUB, q.copy(), 1), q^)


def trunc_div(a: WireExpr, k: Int64) -> WireExpr:
    """`a / k` rounded toward zero, for a constant `k` > 0: the floor, plus one
    where `a` is negative and not a multiple of `k`. NULL stays NULL."""
    var q = floor_div(a, k)
    var inexact = op(
        BinaryOp.BIN_AND,
        op_k(BinaryOp.BIN_LT, a.copy(), 0),
        op(BinaryOp.BIN_NE, op_k(BinaryOp.BIN_MUL, q.copy(), k), a.copy()),
    )
    return when1(inexact^, op_k(BinaryOp.BIN_ADD, q.copy(), 1), q^)


def guard(var value: WireExpr, var missing: WireExpr, var ok: WireExpr, message: String) -> WireExpr:
    """`value` where `missing` or `ok` holds, and the run-time refusal quoting
    `message` for any other row."""
    var conditions = List[WireExpr]()
    conditions.append(missing^)
    conditions.append(ok^)
    var results = List[WireExpr]()
    results.append(text_lit("0"))
    results.append(text_lit("0"))
    var check = when(conditions, results, text_lit(message))
    return op(BinaryOp.BIN_ADD, value^, cast_to(check^, ARROW_INT64))


def timestamp_arrow(unit: String) -> UInt32:
    """The Arrow type id of a timestamp of `unit`."""
    return 22 + _unit_index(unit)


def duration_arrow(unit: String) -> UInt32:
    """The Arrow type id of a duration of `unit`."""
    return 34 + _unit_index(unit)


def _unit_index(unit: String) -> UInt32:
    if unit == "s":
        return 0
    if unit == "ms":
        return 1
    if unit == "us":
        return 2
    return 3


def as_timestamp(var count: WireExpr, unit: String) -> WireExpr:
    """An Int64 count of `unit` ticks since the epoch as a timestamp of `unit`."""
    return relabel(count^, timestamp_arrow(unit), DTypeCode._DT_INT64)


def as_duration(var count: WireExpr, unit: String) -> WireExpr:
    """An Int64 count of `unit` ticks as a duration of `unit`."""
    return relabel(count^, duration_arrow(unit), DTypeCode._DT_INT64)


def as_date(var days: WireExpr, checked: Bool) -> WireExpr:
    """An Int64 count of days since the epoch as a date32. With `checked`, a
    count outside Int32, which a date32 cannot hold, is refused at run time
    instead of wrapping into another day."""
    if checked:
        var fits = op(
            BinaryOp.BIN_AND,
            op_k(BinaryOp.BIN_GE, days.copy(), _INT32_MIN),
            op_k(BinaryOp.BIN_LE, days.copy(), _INT32_MAX),
        )
        days = guard(days.copy(), is_null(days.copy()), fits^, "date out of range: a date32 holds a day count within int32")
    return relabel(cast_to(days^, ARROW_INT32), ARROW_DATE32, DTypeCode._DT_INT32)


# --- parsing text ----------------------------------------------------------------

comptime _LIT = 0
comptime _FIELD = 1
comptime _FRAC = 2


@fieldwise_init
struct _Token(Copyable, Movable):
    """Text the format matches as it is (`_LIT`, `text` its regex), a number
    (`_FIELD`, `name` the field, `text` the regex of its digits), or the 1 to
    6 digits of a fraction of a second after the regex `text` (`_FRAC`)."""

    var kind: Int
    var text: String
    var name: String


def _quoted(s: String) -> String:
    """`s` as Python's `repr` writes a str without escapes."""
    if "'" in s and '"' not in s:
        return '"' + s + '"'
    return "'" + s + "'"


def _escaped(ch: String) -> String:
    """The regex that matches the text `ch` as it is."""
    var specials = String("\\.^$*+?()[]{}|")
    if ch.byte_length() == 1 and ch in specials:
        return "\\" + ch
    return ch


def _field_of(directive: String) -> String:
    if directive == "%Y":
        return "year"
    if directive == "%m":
        return "month"
    if directive == "%d":
        return "day"
    if directive == "%H":
        return "hour"
    if directive == "%M":
        return "minute"
    if directive == "%S":
        return "second"
    return ""


def _format_tokens(fmt: String, verb: String) raises KomiraError -> List[_Token]:
    """The tokens of a strftime-style format, or the refusal naming the first
    directive this release does not read, or one named twice."""
    var tokens = List[_Token]()
    var seen = List[String]()
    var b = fmt.as_bytes()
    var n = fmt.byte_length()
    var i = 0
    while i < n:
        if Int(b[i]) != ord("%"):
            # One character, all of its bytes.
            var j = i + 1
            while j < n and (Int(b[j]) & 0xC0) == 0x80:
                j += 1
            tokens.append(_Token(_LIT, _escaped(String(fmt[byte=i:j])), ""))
            i = j
            continue
        var directive: String
        var token: _Token
        if i + 2 < n and Int(b[i + 1]) == ord(".") and Int(b[i + 2]) == ord("f"):
            directive = "%.f"
            token = _Token(_FRAC, "\\.", "")
        else:
            directive = String(fmt[byte=i : min(i + 2, n)])
            if directive == "%%":
                tokens.append(_Token(_LIT, "%", ""))
                i += 2
                continue
            var name = _field_of(directive)
            if name == "":
                var shown = directive if directive.byte_length() == 2 else "a lone %"
                raise unsupported(
                    verb + ": the format directive " + shown + " is not supported: a format reads "
                    + _DIRECTIVES + ", and other text as it is"
                )
            token = _Token(_FIELD, "[0-9]{4}" if name == "year" else "[0-9]{1,2}", name)
        for s in seen:
            if s == directive:
                raise unsupported(verb + ": the format names " + directive + " twice")
        seen.append(directive)
        tokens.append(token^)
        i += directive.byte_length()
    return tokens^


def _iso_tokens(with_time: Bool) -> List[_Token]:
    var t = List[_Token]()
    t.append(_Token(_FIELD, "[0-9]{4}", "year"))
    t.append(_Token(_LIT, "-", ""))
    t.append(_Token(_FIELD, "[0-9]{2}", "month"))
    t.append(_Token(_LIT, "-", ""))
    t.append(_Token(_FIELD, "[0-9]{2}", "day"))
    if not with_time:
        return t^
    t.append(_Token(_LIT, "(?:[T ]", ""))
    t.append(_Token(_FIELD, "[0-9]{2}", "hour"))
    t.append(_Token(_LIT, ":", ""))
    t.append(_Token(_FIELD, "[0-9]{2}", "minute"))
    t.append(_Token(_LIT, ":", ""))
    t.append(_Token(_FIELD, "[0-9]{2}", "second"))
    t.append(_Token(_LIT, "(?:", ""))
    t.append(_Token(_FRAC, "\\.", ""))
    t.append(_Token(_LIT, ")?)?", ""))
    return t^


def _pattern(tokens: List[_Token], capture: String = "", digit: Int = 0) -> String:
    """The regex of `tokens` with one capturing group: the field `capture`, or
    digit `digit` (1 to 6) of the fraction; none when both are unset."""
    var out = String("")
    for t in tokens:
        if t.kind == _LIT:
            out += t.text
        elif t.kind == _FIELD:
            out += ("(" + t.text + ")") if t.name == capture else t.text
        elif digit > 0:
            out += t.text + "[0-9]{" + String(digit - 1) + "}([0-9])[0-9]{0," + String(_FRACTION_DIGITS - digit) + "}"
        else:
            out += t.text + "[0-9]{1," + String(_FRACTION_DIGITS) + "}"
    return out^


def _number(child: WireExpr, pattern: String) -> WireExpr:
    """The digits group 1 of the anchored `pattern` captures, as an Int64;
    NULL where the text does not match or the group took no part."""
    var text = regexp(RegexpOp.REGEXP_EXTRACT, child.copy(), "^" + pattern + "$", 1)
    return cast_to(text^, ARROW_INT64, True)


def _or_zero(node: WireExpr) -> WireExpr:
    return when1(is_null(node.copy()), int_lit(0), node.copy())


def _outside(node: WireExpr, low: Int64, high: Int64) -> WireExpr:
    return op(BinaryOp.BIN_OR, op_k(BinaryOp.BIN_LT, node.copy(), low), op_k(BinaryOp.BIN_GT, node.copy(), high))


def _mod_is_zero(node: WireExpr, k: Int64) -> WireExpr:
    return op_k(BinaryOp.BIN_EQ, op_k(BinaryOp.BIN_MOD, node.copy(), k), 0)


def _sum(var nodes: List[WireExpr]) -> WireExpr:
    """The sum of `nodes` (at least one) as a balanced tree, so that it nests
    as the logarithm of its length: a plan's records nest only so deep."""
    while len(nodes) > 1:
        var next = List[WireExpr]()
        var i = 0
        while i + 1 < len(nodes):
            next.append(op(BinaryOp.BIN_ADD, nodes[i].copy(), nodes[i + 1].copy()))
            i += 2
        if i < len(nodes):
            next.append(nodes[i].copy())
        nodes = next^
    return nodes[0].copy()


def _not_a_day(year: WireExpr, month: WireExpr, day: WireExpr) -> List[WireExpr]:
    """The predicates that each find a day the month does not have: before
    the 1st, after the 31st, the 31st of a 30-day month, after February
    29th, and February 29th of a year that is not a leap year."""
    var february = op_k(BinaryOp.BIN_EQ, month.copy(), 2)
    var common_year = op(
        BinaryOp.BIN_OR,
        op_k(BinaryOp.BIN_NE, op_k(BinaryOp.BIN_MOD, year.copy(), 4), 0),
        op(BinaryOp.BIN_AND, _mod_is_zero(year, 100), op_k(BinaryOp.BIN_NE, op_k(BinaryOp.BIN_MOD, year.copy(), 400), 0)),
    )
    var thirty = op(
        BinaryOp.BIN_OR,
        op(BinaryOp.BIN_OR, op_k(BinaryOp.BIN_EQ, month.copy(), 4), op_k(BinaryOp.BIN_EQ, month.copy(), 6)),
        op(BinaryOp.BIN_OR, op_k(BinaryOp.BIN_EQ, month.copy(), 9), op_k(BinaryOp.BIN_EQ, month.copy(), 11)),
    )
    var out = List[WireExpr]()
    out.append(op_k(BinaryOp.BIN_LT, day.copy(), 1))
    out.append(op_k(BinaryOp.BIN_GT, day.copy(), 31))
    out.append(op(BinaryOp.BIN_AND, thirty^, op_k(BinaryOp.BIN_GT, day.copy(), 30)))
    out.append(op(BinaryOp.BIN_AND, february.copy(), op_k(BinaryOp.BIN_GT, day.copy(), 29)))
    out.append(
        op(BinaryOp.BIN_AND, op(BinaryOp.BIN_AND, february^, op_k(BinaryOp.BIN_EQ, day.copy(), 29)), common_year^)
    )
    return out^


def _civil_terms(year: WireExpr, month: WireExpr, day: WireExpr, per_day: Int64) -> List[WireExpr]:
    """Terms whose sum is `per_day` times the days since 1970-01-01 of a year
    0 to 9999, a month 1 to 12 and a day 1 to 31: Hinnant's days_from_civil
    on the year plus 400, so that every division is of a number that is not
    negative, less the 146097 days of that era. The year of a date in January
    or February counts from the March before, which `(month + 9) / 12` (0 for
    those two months, 1 for the rest) leaves out."""
    var shifted = op(
        BinaryOp.BIN_ADD,
        op_k(BinaryOp.BIN_ADD, year.copy(), 399),
        op_k(BinaryOp.BIN_DIV, op_k(BinaryOp.BIN_ADD, month.copy(), 9), 12),
    )
    var yoe = op_k(BinaryOp.BIN_MOD, shifted.copy(), 400)
    var mp = op_k(BinaryOp.BIN_MOD, op_k(BinaryOp.BIN_ADD, month.copy(), 9), 12)
    var days = List[WireExpr]()
    var factors = List[Int64]()
    days.append(op_k(BinaryOp.BIN_DIV, shifted^, 400))
    factors.append(146_097)
    days.append(yoe.copy())
    factors.append(365)
    days.append(op_k(BinaryOp.BIN_DIV, yoe.copy(), 4))
    factors.append(1)
    days.append(op_k(BinaryOp.BIN_DIV, yoe^, 100))
    factors.append(-1)
    days.append(op_k(BinaryOp.BIN_DIV, op_k(BinaryOp.BIN_ADD, op_k(BinaryOp.BIN_MUL, mp^, 153), 2), 5))
    factors.append(1)
    days.append(day.copy())
    factors.append(1)
    var out = List[WireExpr]()
    for i in range(len(days)):
        var k = factors[i] * per_day
        if k == 1:
            out.append(days[i].copy())
        else:
            out.append(op_k(BinaryOp.BIN_MUL, days[i].copy(), k))
    out.append(int_lit(-(1 + 719_468 + 146_097) * per_day))
    return out^


def _has(tokens: List[_Token], name: String) -> Bool:
    for t in tokens:
        if t.kind == _FIELD and t.name == name:
            return True
    return False


def _has_fraction(tokens: List[_Token]) -> Bool:
    for t in tokens:
        if t.kind == _FRAC:
            return True
    return False


def parse(child: WireExpr, fmt: Optional[String], to_date: Bool, strict: Bool, verb: String) raises KomiraError -> WireExpr:
    """The text column `child` read by `fmt` (None: ISO 8601) as an Int64
    count: days when `to_date`, microseconds otherwise, both since 1970-01-01.
    With `strict`, a text that does not match or names a day or a time that
    does not exist is refused at run time; without, its row is NULL. A NULL
    text is NULL."""
    var tokens: List[_Token]
    var shown: String
    if fmt:
        tokens = _format_tokens(fmt.value(), verb)
        shown = _quoted(fmt.value())
    else:
        tokens = _iso_tokens(not to_date)
        shown = ISO_DATE_TEXT if to_date else ISO_TEXT
    var timed = _has(tokens, "hour") or _has(tokens, "minute") or _has(tokens, "second") or _has_fraction(tokens)
    if to_date and timed:
        raise unsupported(verb + " reads a date, and the format " + shown + " names a time of day")
    var names: List[String] = ["year", "month", "day", "hour", "minute", "second"]
    var defaults: List[Int64] = [1900, 1, 1, 0, 0, 0]
    var value = List[WireExpr]()
    for i in range(len(names)):
        if _has(tokens, names[i]):
            var number = _number(child, _pattern(tokens, capture=names[i]))
            if i >= 3:
                value.append(_or_zero(number))
            else:
                value.append(number^)
        else:
            value.append(int_lit(defaults[i]))
    # Each check is an arm of one CASE rather than a term of one AND, so the
    # plan nests only as deep as its deepest check. A check is NULL only
    # where a field did not match, which the first arm has already refused.
    var bad = List[WireExpr]()
    bad.append(_unary(UnaryOp.UN_NOT, regexp(RegexpOp.REGEXP_FULL_MATCH, child.copy(), _pattern(tokens), 0)))
    var lows: List[Int64] = [0, 1, 0, 0, 0, 0]
    var highs: List[Int64] = [0, 12, 0, 23, 59, 59]
    var ranged: List[Int] = [1, 3, 4, 5]
    for k in range(len(ranged)):
        var i = ranged[k]
        if _has(tokens, names[i]):
            bad.append(_outside(value[i], lows[i], highs[i]))
    if _has(tokens, "day"):
        bad.extend(_not_a_day(value[0], value[1], value[2]))
    var per_day: Int64 = 1 if to_date else DAY_SECONDS * 1_000_000
    var terms = _civil_terms(value[0], value[1], value[2], per_day)
    if not to_date:
        var seconds: List[Int64] = [3_600, 60, 1]
        for i in range(3):
            if _has(tokens, names[3 + i]):
                terms.append(op_k(BinaryOp.BIN_MUL, value[3 + i].copy(), seconds[i] * 1_000_000))
        if _has_fraction(tokens):
            var place: Int64 = 100_000
            for digit in range(1, _FRACTION_DIGITS + 1):
                var d = _or_zero(_number(child, _pattern(tokens, digit=digit)))
                terms.append(op_k(BinaryOp.BIN_MUL, d^, place))
                place //= 10
    var count = _sum(terms^)
    # A NULL text is NULL even where the format names no field the text
    # gives, so that every field is a default.
    var conditions = List[WireExpr]()
    conditions.append(is_null(child.copy()))
    var nulls = List[WireExpr]()
    nulls.append(null_int())
    if strict:
        var message = verb + ": a value does not match the format " + shown + ", or names a day or a time that does not exist"
        var messages = List[WireExpr]()
        for _ in range(len(bad)):
            messages.append(text_lit(message))
        var check = when(bad, messages, text_lit("0"))
        return when(conditions, nulls, op(BinaryOp.BIN_ADD, count^, cast_to(check^, ARROW_INT64)))
    for b in bad:
        conditions.append(b.copy())
        nulls.append(null_int())
    return when(conditions, nulls, count^)
