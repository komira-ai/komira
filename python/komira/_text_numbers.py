"""Text read as a number the way pandas and polars read it.

The engine's cast from a string to a number reads text as DuckDB does, which
is what SQL `CAST` means. A skin's cast means what its library means, and
pandas and polars accept far less: neither reads `'2.5'` as an integer,
`'1e3'` as an integer, or `'0x1F'` at all, and polars takes no whitespace and
no `_`. So a skin's cast from a string first holds the text to its library's
grammar with a regular expression, and only text that passes reaches the
engine's cast. Every text that passes has one value under each grammar, an
exact integer or the correctly rounded float, so the engine's value is the
library's.

- **pandas** (`Series.astype`, `DataFrame.astype`) reads each value with
  Python's `int()` or `float()`: the six ASCII spaces and the Unicode spaces
  `str.isspace()` names around the number, a sign, `_` between two digits,
  and for a float a `.`, an exponent, `inf`, `infinity` and `nan` in any case.
  A float32 is the float64 rounded again, as numpy rounds it (a finite
  double past float32's range is an infinity, where the engine's cast from a
  float64 to a float32 raises as DuckDB's does). A value that
  does not convert fails the query. The Unicode spaces are removed before the
  engine's cast, which strips only the ASCII ones.
- **polars** (`Expr.cast`) reads ASCII only: a sign and digits for an
  integer; a sign, digits on either side of a `.`, an exponent, `inf`,
  `infinity` and `nan` for a float. A float32 is rounded once, from the text.
  `strict=False` makes a value that does not convert null, `strict=True` fails
  the query.

A value out of the integer target's range fails the query (pandas, polars
strict) or is null (polars `strict=False`), as the engine's cast does; a
float past the range is an infinity in all three.

One departure: Python reads every Unicode decimal digit (`'٣'` is 3), and
komira reads the digits 0-9 only, so pandas text holding another digit fails
the query instead of giving pandas' number. A pandas text that fails and
holds a character outside ASCII (other than a Unicode space) says so in its
message, since it may be such a digit.

The failure is the engine's cast error. A text that does not pass is cast
with a prefix that cannot read as a number, so the error names the text and
why: `Could not convert string 'astype(int64) cannot read the text: 3.5' to
INT64`. pandas' float32 is read as a float64 first, so its message names
DOUBLE.
"""

from __future__ import annotations

from . import _ops

__all__ = ["NUMBERS", "STRINGS", "pandas_cast", "polars_cast"]

# The Arrow types of a string column, and the numbers the engine reads text as.
STRINGS = frozenset({"string", "large_string", "string_view", "utf8_view"})
NUMBERS = frozenset({"int32", "int64", "float32", "float64"})

# The characters Python's `int()` and `float()` strip around a number: the six
# ASCII spaces and the Unicode spaces. U+001C..U+001F, which `str.isspace()`
# also names, are not stripped by `int()` or `float()`.
_ASCII_SPACES = " \t\n\x0b\x0c\r"
_UNICODE_SPACES = (
    "\x85",
    "\xa0",
    "\u1680",
    *(chr(c) for c in range(0x2000, 0x200B)),
    "\u2028",
    "\u2029",
    "\u202f",
    "\u205f",
    "\u3000",
)

# The engine's regular expressions match bytes, so a Unicode space is an
# alternative of its UTF-8 bytes, never a member of a `[...]` class.
_UNICODE_SPACE = "(?:" + "|".join(_UNICODE_SPACES) + ")"
_PY_SPACE = "(?:[" + _ASCII_SPACES + "]|" + "|".join(_UNICODE_SPACES) + ")*"
_PY_DIGITS = "[0-9]+(?:_[0-9]+)*"
_SPECIAL = "(?i:inf|infinity|nan)"

_PANDAS = {
    "int": _PY_SPACE + "[+-]?" + _PY_DIGITS + _PY_SPACE,
    "float": (
        _PY_SPACE
        + "[+-]?(?:(?:"
        + _PY_DIGITS
        + r"(?:\.(?:"
        + _PY_DIGITS
        + r")?)?|\."
        + _PY_DIGITS
        + ")(?:[eE][+-]?"
        + _PY_DIGITS
        + ")?|"
        + _SPECIAL
        + ")"
        + _PY_SPACE
    ),
}
_POLARS = {
    "int": "[+-]?[0-9]+",
    "float": r"[+-]?(?:(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?|" + _SPECIAL + ")",
}

# The text is ASCII but for its Unicode spaces (U+0001..U+007F; NUL counts as
# outside ASCII). A text that fails and is not names that in its message,
# since it may hold the digits of another script, which Python reads.
_ASCII_OR_SPACE = "(?:[\x01-\x7f]|" + "|".join(_UNICODE_SPACES) + ")*"

# The polars dtype names of the four numbers, for the messages.
_POLARS_NAMES = {"int32": "Int32", "int64": "Int64", "float32": "Float32", "float64": "Float64"}


def _kind(target: str) -> str:
    return "int" if target.startswith("int") else "float"


def _passes(node: _ops.Node, pattern: str) -> _ops.Node:
    return _ops.Regexp("full_match", node, pattern)


def _refused(prefix: str, node: _ops.Node) -> _ops.Node:
    """The text behind a prefix no grammar reads as a number."""
    return _ops.StringFnN("concat", (_ops.Lit(prefix), node))


def pandas_cast(node: _ops.Node, target: str) -> _ops.Node:
    """`node`, a string, cast to the number `target` as pandas' `astype` casts
    it (module docstring)."""
    stripped = _ops.Regexp("replace", node, _UNICODE_SPACE, "", "g")
    fails = _ops.Unary("not", _passes(node, _PANDAS[_kind(target)]))
    outside_ascii = _ops.Unary("not", _passes(node, _ASCII_OR_SPACE))
    text = _ops.When(
        (
            (
                _ops.BoolOp("and", fails, outside_ascii),
                _refused(f"astype({target}) cannot read the text, which holds a character outside ASCII: ", node),
            ),
            (fails, _refused(f"astype({target}) cannot read the text: ", node)),
        ),
        stripped,
    )
    if target == "float32":
        return _float32_of_float64(_ops.Cast(text, "float64"))
    return _ops.Cast(text, target)


# The least double that numpy rounds to a float32 infinity: the midpoint of
# float32's largest finite value and 2**128, where ties-to-even picks 2**128.
_FLOAT32_OVERFLOW = 3.4028235677973366e38


def _between(x: _ops.Node, low: float, high: float) -> _ops.Node:
    """`low <= x <= high`: false for a NaN whether a NaN compares false with
    everything (IEEE) or above every float (DuckDB)."""
    return _ops.BoolOp("and", _ops.Compare("ge", x, _ops.Lit(low)), _ops.Compare("le", x, _ops.Lit(high)))


def _float32_of_float64(x: _ops.Node) -> _ops.Node:
    """The float64 `x` rounded to float32 as numpy rounds it: from the
    overflow threshold on, an infinity of its sign. The engine's own cast
    raises there, as DuckDB's does, so the infinities are chosen first."""
    return _ops.Cast(
        _ops.When(
            (
                (_between(x, _FLOAT32_OVERFLOW, float("inf")), _ops.Lit(float("inf"))),
                (_between(x, float("-inf"), -_FLOAT32_OVERFLOW), _ops.Lit(float("-inf"))),
            ),
            x,
        ),
        "float32",
    )


def polars_cast(node: _ops.Node, target: str, try_cast: bool) -> _ops.Node:
    """`node`, a string, cast to the number `target` as polars' `cast` casts
    it, null where it does not convert when `try_cast` (module docstring)."""
    fails = _ops.Unary("not", _passes(node, _POLARS[_kind(target)]))
    if try_cast:
        return _ops.Cast(_ops.When(((fails, _ops.Lit("")),), node), target, True)
    prefix = f"cast({_POLARS_NAMES[target]}, strict=True) cannot read the text: "
    return _ops.Cast(_ops.When(((fails, _refused(prefix, node)),), node), target)
