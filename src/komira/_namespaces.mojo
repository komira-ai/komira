"""The plan of the `.str` and `.dt` functions of an Expr, as komira's Python
frames build them (python/komira/pl/_expr.py and _dt.py), with their
refusals.

- `str.to_lowercase`, `str.to_uppercase` and `str.len_chars` are the engine's
  string functions `lower`, `upper` and `length`: a String, or an Int64 for
  `length` (polars: UInt32), nullable, as the engine types them.
- `str.starts_with`, `str.ends_with` and `str.contains(literal=True)` are its
  string tests against the text given: a Boolean, nullable.
- `str.strip_chars`, `str.strip_chars_start` and `str.strip_chars_end` are a
  regular-expression replace (`regexp_replace(s, pattern, '', 'g')`) of a
  run of the characters given, or of Unicode's White_Space when none are, at
  both ends, the start or the end: an alternation of the characters, each
  written as its own text, since the engine's regular expressions read
  bytes. A String, nullable; the input itself for an empty set. As in
  Python's komira.pl (komira/_text.py), the input must be a column: over a
  computed String the frame is refused when it runs.
- `+` of two String expressions is `concat` under a CASE whose arm for a
  NULL operand is that operand, so the answer is NULL where either is, as
  polars' is (`string_plus`); a String literal needs no arm.
- `dt.truncate("1d" | "1w" | "1mo")` is the EXTRACT of `trunc_day`,
  `trunc_week` or `trunc_month` (DuckDB's `date_trunc`): the input's own
  field, renamed `date_trunc`, so a Date stays a Date and a Datetime keeps
  its unit.
- `dt.epoch`, `dt.total_days`, `dt.total_seconds`, `str.to_date`,
  `str.to_datetime` and `from_epoch` are komira/_temporal.mojo's.

Refused by name (EXPRESSION_UNSUPPORTED, at stage BIND), with the message of
komira's Python frames: `str.contains` with a regular expression (polars'
default, `literal=False`); `dt.truncate` to a multiple of a unit (`"2d"`) or
to another unit (`"1h"`); and, once the input is typed, a string function of
an input that is not a String, a truncation of one that is not a Date or a
Datetime, and of a Datetime with a time zone. The first two are refused
before the input is typed, as Python refuses them when the expression is
built.
"""

from komira_error import KomiraError
from plan_proto.plan import (
    WireExpr,
    WireExtract,
    WireField,
    WireRegexp,
    WireStringFn,
    WireStringFnN,
    WireStringOp,
    WireWhen,
    WireWhenCase,
)
from plan_proto.plan_vocabulary import DTypeCode, ExtractField, RegexpOp, StringFn, StringFnN, StringOp, UnaryOp

from ._plan import Typed, _expr, _renamed, _unary, field, scalar
from ._types import (
    ARROW_BOOL,
    ARROW_DATE32,
    ARROW_INT64,
    ARROW_STRING,
    arrow_name,
    is_string,
    is_timestamp,
    unsupported,
)
from ._temporal import is_temporal_fn, temporal_fn
from .expr import Expr, _EPOCH, _FROM_EPOCH, _PARSE, _STRIP, _STR_FN, _STR_OP, _TOTAL, _TRUNCATE

comptime _LISTED = "'1d', '1w' or '1mo'"

# The characters that mean something in the engine's regular expressions.
comptime _META = ".^$*+?{}[]\\|()"


def is_namespaced(e: Expr) -> Bool:
    """Whether `e` is a `.str` or a `.dt` function."""
    return e._kind == _STR_FN or e._kind == _STR_OP or e._kind == _TRUNCATE or e._kind == _STRIP or is_temporal_fn(e)


def white_space() -> String:
    """Unicode's White_Space, the characters `strip_chars()` strips (Rust's
    `char::is_whitespace`, which polars uses)."""
    var points: List[Int] = [
        0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0x85, 0xA0, 0x1680,
        0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200A,
        0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
    ]
    var out = String("")
    for cp in points:
        out += chr(cp)
    return out^


def literal_pattern(text: String) -> String:
    """The regular expression that matches the text `text` itself."""
    var out = String("")
    for c in text.codepoint_slices():
        var ch = String(c)
        if ch.byte_length() == 1 and ch in String(_META):
            out += "\\"
        out += ch
    return out^


def strip_pattern(characters: String, side: Int) -> String:
    """The pattern of a run of the characters `characters` at both ends
    (`side` 0), the start (1) or the end (2): an alternation of each
    character once, as its own text."""
    var seen = List[String]()
    var alternatives = String("")
    for c in characters.codepoint_slices():
        var ch = String(c)
        if ch in seen:
            continue
        seen.append(ch)
        if alternatives != "":
            alternatives += "|"
        alternatives += literal_pattern(ch)
    var run = "(?:" + alternatives + ")+"
    if side == 1:
        return "^" + run
    if side == 2:
        return run + "$"
    return "^" + run + "|" + run + "$"


def _null_arm(value: WireExpr) -> WireWhenCase:
    """The CASE arm that answers `value` (a NULL) where `value` is NULL."""
    var cond = List[WireExpr]()
    cond.append(_unary(UnaryOp.UN_IS_NULL, value.copy()))
    var result = List[WireExpr]()
    result.append(value.copy())
    return WireWhenCase(cond^, result^)


def string_plus(left: WireExpr, left_literal: Bool, right: WireExpr, right_literal: Bool) -> WireExpr:
    """`left` and `right` joined, NULL where either is: the engine's concat
    (which skips a NULL) under a CASE whose arm for a NULL operand is that
    operand; a literal, never NULL, has no arm."""
    var args = List[WireExpr]()
    args.append(left.copy())
    args.append(right.copy())
    var joined = _expr(24)
    joined.string_fn_n.append(WireStringFnN(StringFnN(StringFnN.STRFNN_CONCAT), args^))
    var cases = List[WireWhenCase]()
    if not left_literal:
        cases.append(_null_arm(left))
    if not right_literal:
        cases.append(_null_arm(right))
    if len(cases) == 0:
        return joined^
    var default = List[WireExpr]()
    default.append(joined^)
    var e = _expr(10)
    e.when.append(WireWhen(cases^, default^))
    return e^


def _quoted(s: String) -> String:
    """`s` as Python's `repr` writes a str without escapes: in single quotes,
    or in double quotes when it holds a single quote and no double one."""
    if "'" in s and '"' not in s:
        return '"' + s + '"'
    return "'" + s + "'"


def name_of(e: Expr) -> String:
    """The polars name of the function `e`, its namespace first."""
    if e._kind == _TRUNCATE:
        return "dt.truncate"
    if e._kind == _EPOCH:
        return "dt.epoch"
    if e._kind == _TOTAL:
        return "dt.total_days" if e._op == 0 else "dt.total_seconds"
    if e._kind == _FROM_EPOCH:
        return "from_epoch"
    if e._kind == _PARSE:
        return "str.to_date" if e._op == 0 else "str.to_datetime"
    if e._kind == _STRIP:
        if e._op == 1:
            return "str.strip_chars_start"
        if e._op == 2:
            return "str.strip_chars_end"
        return "str.strip_chars"
    if e._kind == _STR_FN:
        if e._op == StringFn.STRFN_LOWER:
            return "str.to_lowercase"
        if e._op == StringFn.STRFN_UPPER:
            return "str.to_uppercase"
        return "str.len_chars"
    if e._op == StringOp.STR_STARTS_WITH:
        return "str.starts_with"
    if e._op == StringOp.STR_ENDS_WITH:
        return "str.ends_with"
    return "str.contains"


def arguments(e: Expr) -> String:
    """The arguments of the function `e` in polars' spelling, for a
    refusal."""
    if e._kind == _STR_FN or (e._kind == _STRIP and not e._bool):
        return ""
    if e._kind == _EPOCH or e._kind == _FROM_EPOCH:
        return 'time_unit="' + e._text + '"'
    if e._kind == _TOTAL:
        return "fractional=True" if e._bool else ""
    if e._kind == _PARSE:
        var parts = String("")
        if len(e._args) > 1:
            parts = String('"') + e._args[1]._text + '"'
        if e._op == 1:
            parts += (", " if parts != "" else "") + 'time_unit="' + e._text + '"'
        if not e._bool:
            parts += (", " if parts != "" else "") + "strict=False"
        return parts
    var text = String('"') + e._text + '"'
    if e._kind == _STR_OP and e._op == StringOp.STR_CONTAINS and e._bool:
        text += ", literal=True"
    return text


def _is_multiple(every: String) -> Bool:
    """Whether `every` is digits then `d`, `w` or `mo`, as Python's
    `(\\d+)(d|w|mo)` matches it whole."""
    var unit = 2 if every.endswith("mo") else (1 if every.endswith("d") or every.endswith("w") else 0)
    var digits = every.byte_length() - unit
    if unit == 0 or digits == 0:
        return False
    var b = every.as_bytes()
    for i in range(digits):
        if Int(b[i]) < ord("0") or Int(b[i]) > ord("9"):
            return False
    return True


def truncate_unit(every: String) raises KomiraError -> Int:
    """The engine's EXTRACT unit of the duration `every`, or the refusal
    naming it."""
    if every == "1d":
        return ExtractField.EXTRACT_TRUNC_DAY
    if every == "1w":
        return ExtractField.EXTRACT_TRUNC_WEEK
    if every == "1mo":
        return ExtractField.EXTRACT_TRUNC_MONTH
    if _is_multiple(every):
        raise unsupported(
            "dt.truncate: every=" + _quoted(every)
            + " is a multiple of a unit, and the plan cuts to one whole day, week or month: use " + _LISTED
        )
    raise unsupported("dt.truncate: every=" + _quoted(every) + " is not a duration this release truncates to: use " + _LISTED)


def _one(var child: WireExpr) -> List[WireExpr]:
    var c = List[WireExpr]()
    c.append(child^)
    return c^


def _truncated(unit: Int, child: Typed) raises KomiraError -> Typed:
    var found = child.field.arrow_type_id
    if found != ARROW_DATE32 and not is_timestamp(found):
        raise unsupported("dt.truncate needs a Date or a Datetime expression, and this one is of type " + arrow_name(found))
    if child.field.tz != "":
        raise unsupported(
            "dt.truncate of a Datetime with the time zone " + child.field.tz
            + " is not supported: polars truncates it by the local day, which the plan does not compute"
        )
    var e = _expr(12)
    e.extract.append(WireExtract(ExtractField(unit), _one(child.expr.copy())))
    return Typed(e^, _renamed(child.field, "date_trunc"))


def _stripped(e: Expr, child: Typed) raises KomiraError -> Typed:
    var found = child.field.arrow_type_id
    if not is_string(found):
        raise unsupported(name_of(e) + " needs a String expression, and this one is of type " + arrow_name(found))
    var characters = e._text if e._bool else white_space()
    if characters == "":
        return Typed(child.expr.copy(), child.field.copy())
    var out = _expr(17)
    out.regexp.append(
        WireRegexp(
            RegexpOp(RegexpOp.REGEXP_REPLACE),
            _one(child.expr.copy()),
            strip_pattern(characters, e._op),
            String(""),
            String("g"),
            Int64(0),
            String(""),
        )
    )
    return Typed(out^, field("regexp", ARROW_STRING, 0, True))


def namespaced(e: Expr, fields: List[WireField]) raises KomiraError -> Typed:
    """The `.str` or `.dt` function `e` over the columns `fields`."""
    if is_temporal_fn(e):
        return temporal_fn(e, fields)
    if e._kind == _TRUNCATE:
        var unit = truncate_unit(e._text)
        return _truncated(unit, scalar(e._args[0], fields))
    if e._kind == _STRIP:
        return _stripped(e, scalar(e._args[0], fields))
    if e._kind == _STR_OP and e._op == StringOp.STR_CONTAINS and not e._bool:
        raise unsupported(
            "str.contains: a regular expression pattern is not supported yet; "
            + "match the text itself with str.contains(pattern, literal=True)"
        )
    var child = scalar(e._args[0], fields)
    var found = child.field.arrow_type_id
    if not is_string(found):
        raise unsupported(name_of(e) + " needs a String expression, and this one is of type " + arrow_name(found))
    var out: WireExpr
    var f: WireField
    if e._kind == _STR_FN:
        out = _expr(23)
        out.string_fn.append(WireStringFn(StringFn(e._op), _one(child.expr.copy())))
        if e._op == StringFn.STRFN_LENGTH:
            f = field("string_fn", ARROW_INT64, DTypeCode._DT_INT64, True)
        else:
            f = field("string_fn", ARROW_STRING, 0, True)
    else:
        out = _expr(16)
        out.string_op.append(WireStringOp(StringOp(e._op), _one(child.expr.copy()), e._text))
        f = field("str_op", ARROW_BOOL, DTypeCode._DT_BOOL, True)
    return Typed(out^, f^)
