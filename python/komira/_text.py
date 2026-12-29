"""The string verbs both skins share, each built from plan nodes the engine
already runs (docs/design/dataframe_surface_verbs.md): `concat`, `concat_ws`
and `strpos` (`StringFnN`), a CASE (`When`), and the regular expressions
`like`, `extract`, `substr`, `replace` and `split_to_array` (`Regexp`).

- `concat` joins strings and is NULL where any operand is (pandas' `+` and
  `str.cat` without `na_rep`, polars' `+` and `concat_str`): the engine's
  concat skips a NULL, so the node is a CASE whose arm for a NULL operand is
  that operand itself, which is a NULL of the string type.
- `concat_ws` skips the NULL operands (polars' `concat_str(ignore_nulls=True)`):
  the engine's concat_ws.
- `strip` removes a run of the given characters from one or both ends: a
  regular-expression replace of an alternation of the characters, each
  written as its own text (the engine's regular expressions read bytes, so a
  character of two or more bytes is never put in a class). The sets are
  Python's whitespace (`str.strip()`, pandas) and Unicode's White_Space
  (polars, Rust's `char::is_whitespace`), which lacks U+001C to U+001F.
- `split_pieces` gives the first `n` pieces of a string cut at a separator
  and the rest, each NULL where the string has fewer separators, as pandas'
  `str.split(pat, n=n, expand=True)` does; `split_list` gives every piece as
  a list.
- `partition` gives the text before the first separator, the separator and
  the text after it, or the string and two empty strings.
- `matches_empty` says whether a regular expression matches the empty
  string, `polars_reads_as_text` whether polars reads a pattern and its
  value as text, and `polars_replacement` writes a polars replacement string (`$1`,
  `${1}`, `$$`) in the engine's spelling (`\\1`, a literal `$`, `\\\\` for a
  backslash), for polars' `str.replace` and `str.replace_all`.

The regular expressions run over the input as the engine reads it: a column,
not a computed string, so a verb whose node holds one is refused at the
terminal when its input is an expression.
"""

from __future__ import annotations

import re
import string

from . import _ops
from ._errors import UnsupportedOperation

__all__ = [
    "PYTHON_WHITESPACE",
    "UNICODE_WHITE_SPACE",
    "concat",
    "concat_ws",
    "literal_pattern",
    "matches_empty",
    "partition",
    "polars_reads_as_text",
    "polars_replacement",
    "split_list",
    "split_pieces",
    "strip",
]

# Unicode's White_Space, the characters Rust's `char::is_whitespace` (polars)
# strips.
UNICODE_WHITE_SPACE = (
    "\t\n\x0b\x0c\r \x85\xa0"
    "\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009"
    "\u200a\u2028\u2029\u202f\u205f\u3000"
)
# The characters Python's `str.strip()` strips (those `str.isspace()` holds
# for): Unicode's White_Space and the four separators U+001C to U+001F.
PYTHON_WHITESPACE = UNICODE_WHITE_SPACE + "\x1c\x1d\x1e\x1f"

# The characters that mean something in the engine's regular expressions.
_META = frozenset(".^$*+?{}[]\\|()")

_ANY = "(?s:.*?)"
_REST = "(?s:.*)"


def literal_pattern(text: str) -> str:
    """The regular expression that matches the text `text` itself."""
    return "".join("\\" + ch if ch in _META else ch for ch in text)


def _is_null(node: _ops.Node) -> _ops.Node:
    return _ops.Unary("is_null", node)


def _joined(node: _ops.Node) -> tuple[_ops.Node, ...] | None:
    """The operands of `node` when it is a `concat` this module built, so a
    chain `a + b + c` is one CASE over one concat (a concat of literals alone
    has no CASE)."""
    if isinstance(node, _ops.StringFnN) and node.op == "concat" and all(isinstance(a, _ops.Lit) for a in node.args):
        return node.args
    if not isinstance(node, _ops.When) or not isinstance(node.default, _ops.StringFnN):
        return None
    if node.default.op != "concat":
        return None
    args = node.default.args
    if node.cases != tuple((_is_null(a), a) for a in args if not isinstance(a, _ops.Lit)):
        return None
    return args


def concat(operands: tuple[_ops.Node, ...]) -> _ops.Node:
    """The operands joined, NULL where any of them is."""
    flat: list[_ops.Node] = []
    for node in operands:
        flat.extend(_joined(node) or (node,))
    args = tuple(flat)
    joined = _ops.StringFnN("concat", args)
    guards = tuple((_is_null(a), a) for a in args if not isinstance(a, _ops.Lit))
    return _ops.When(guards, joined) if guards else joined


def concat_ws(separator: str, operands: tuple[_ops.Node, ...]) -> _ops.Node:
    """The operands that are not NULL joined by `separator` ('' when all are
    NULL)."""
    return _ops.StringFnN("concat_ws", (_ops.Lit(separator), *operands))


def strip(child: _ops.Node, chars: str, side: str) -> _ops.Node:
    """`child` with each run of the characters `chars` removed at the start
    (`side` "left"), the end ("right") or both ("both"); `child` itself when
    `chars` is empty."""
    if chars == "":
        return child
    run = "(?:" + "|".join(literal_pattern(ch) for ch in dict.fromkeys(chars)) + ")+"
    pattern = {"both": f"^{run}|{run}$", "left": f"^{run}", "right": f"{run}$"}[side]
    return _ops.Regexp("replace", child, pattern, replacement="", flags="g")


def _group_or_null(child: _ops.Node, pattern: str) -> _ops.Node:
    """The text of group 1 of `pattern` in `child`, NULL where it does not
    match (the engine's extract gives '' there, and its substr NULL)."""
    return _ops.When(
        ((_ops.Regexp("like", child, pattern), _ops.Regexp("extract", child, pattern, group=1)),),
        _ops.Regexp("substr", child, pattern),
    )


def split_pieces(child: _ops.Node, separator: str, n: int) -> tuple[_ops.Node, ...]:
    """The `n + 1` columns of `child` split at the text `separator` at most
    `n` times: piece 0 to `n - 1`, then the rest; NULL past the last piece."""
    sep = literal_pattern(separator)
    out = [_ops.Regexp("extract", child, f"^({_ANY})(?:{sep}|\\z)", group=1)]
    for i in range(1, n):
        out.append(_group_or_null(child, f"^(?:{_ANY}{sep}){{{i}}}({_ANY})(?:{sep}|\\z)"))
    out.append(_group_or_null(child, f"^(?:{_ANY}{sep}){{{n}}}({_REST})\\z"))
    return tuple(out)


def split_list(child: _ops.Node, separator: str) -> _ops.Node:
    """Every piece of `child` cut at the text `separator`, a list."""
    return _ops.Regexp("split_to_array", child, literal_pattern(separator))


def partition(child: _ops.Node, separator: str) -> tuple[_ops.Node, ...]:
    """The text before the first `separator`, the separator and the text after
    it; the string, '' and '' when it has none; NULL three times for NULL."""
    sep = literal_pattern(separator)
    found = _ops.Compare("gt", _ops.StringFnN("strpos", (child, _ops.Lit(separator))), _ops.Lit(0))
    return (
        _ops.Regexp("extract", child, f"^({_ANY})(?:{sep}|\\z)", group=1),
        _ops.When(((_is_null(child), child), (found, _ops.Lit(separator))), _ops.Lit("")),
        _ops.Regexp("extract", child, f"^{_ANY}{sep}({_REST})\\z", group=1),
    )


def matches_empty(pattern: str) -> bool:
    """Does the regular expression `pattern` match the empty string (`""`,
    `x*`, `a?`, `a|`, `^`)? Such a pattern matches between characters, which
    the engine counts in bytes. A pattern Python's `re` cannot read is left to
    the engine, which refuses it by name if it cannot read it either."""
    try:
        return re.compile(pattern).fullmatch("") is not None
    except re.error:
        return False


def polars_reads_as_text(pattern: str) -> bool:
    """Does polars' `str.replace` or `str.replace_all` read `pattern` as the
    text itself? It does when the pattern holds no ASCII punctuation
    (`string.punctuation`), and then it reads the value as text too, so `$1`
    and `$$` stay as written: `replace("a", "$$")` writes `$$`, where
    `replace("(a)", "$$")` writes `$`."""
    return not any(c in string.punctuation for c in pattern)


def _group_count(pattern: str, verb: str) -> int:
    try:
        return re.compile(pattern).groups
    except re.error as e:
        raise UnsupportedOperation(
            f"{verb}: the groups of the pattern {pattern!r} cannot be counted ({e}), and the value refers to one; "
            "write the value without $"
        ) from None


def polars_replacement(value: str, pattern: str, verb: str) -> str:
    """The polars replacement `value` of a match of `pattern` in the engine's
    spelling. polars (the Rust regex crate) reads `$$` as `$`, `$n` and `${n}`
    as group n, `$name` and `${name}` as a named group, and any other `$` as
    itself; a group the pattern does not have gives ''. A backslash is itself."""
    out = []
    i, end = 0, len(value)
    groups = None
    while i < end:
        c = value[i]
        if c == "\\":
            out.append("\\\\")
            i += 1
            continue
        if c != "$":
            out.append(c)
            i += 1
            continue
        if value.startswith("$$", i):
            out.append("$")
            i += 2
            continue
        name, after = _reference(value, i)
        if name is None:
            out.append("$")
            i += 1
            continue
        if _DIGITS.fullmatch(name) is None:
            raise UnsupportedOperation(
                f"{verb}: the value refers to the group named {name!r}, and the engine refers to a group by its "
                "number only: write $1 for the first group"
            )
        number = int(name)
        if number > 9:
            raise UnsupportedOperation(
                f"{verb}: the value refers to group {number}, and the engine refers to groups 0 to 9 only"
            )
        if groups is None:
            groups = _group_count(pattern, verb)
        if number <= groups:
            out.append("\\" + str(number))
        i = after
    return "".join(out)


_NAME = re.compile(r"[0-9A-Za-z_]+")
_DIGITS = re.compile(r"[0-9]+")


def _reference(value: str, i: int) -> tuple[str | None, int]:
    """The group name of the `$` at `i` of `value` and the index after it, or
    (None, i) when that `$` is the character itself."""
    if value.startswith("${", i):
        close = value.find("}", i + 2)
        if close == -1 or close == i + 2:
            return None, i
        return value[i + 2 : close], close + 1
    m = _NAME.match(value, i + 1)
    if m is None:
        return None, i
    return m.group(0), m.end()
