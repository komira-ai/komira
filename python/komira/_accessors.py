"""The `.str`, `.dt` and `.struct` accessors of a `Series` (docs/design/dataframe_surface_verbs.md).

`s.str` is a `StringMethods` for a string column, `s.dt` a `DatetimeMethods`
for a timestamp or date32 column and `s.struct` a `StructMethods` for a struct
column; on a Series of another type the attribute raises `AttributeError`, so
`hasattr(s, "str")` is False. Every method returns a
Series of the same frame (`Series._derive`): it builds one expression node over
the Series' node and runs nothing. The verbs that give one column per piece
(`split(expand=True)`, `partition`, `extract(expand=True)`) return a DataFrame
of those columns over the same rows instead, which `df[[...]] = ` takes back
into the frame. A missing value in gives a missing value out (`extract` of a
string that does not match gives '', as the engine's regexp_extract does,
where pandas gives NaN).

`.str` builds, with the pandas defaults kept:

- `lower`, `upper`, `len` (characters, int64);
- `startswith`, `endswith` and `contains(regex=False)` as string tests, and
  `contains`, `match` and `fullmatch` as regular-expression tests (`match` is
  `contains` anchored at the start, `fullmatch` anchored at both ends);
- `replace`, of every occurrence, literal or by regular expression;
- `slice(start, stop)` with non-negative bounds and no step;
- `pad`, which never cuts a string longer than `width` (the engine's padding
  does, so the node keeps a longer string as it is);
- `extract(pat, expand=False)` of the one capture group, and
  `extract(pat)` of up to nine groups as a frame whose columns are the
  groups' names, or their numbers from "0" for a group with no name; a
  string that does not match gives '', not a missing value;
- `strip`, `lstrip` and `rstrip` of Python's whitespace, or of the
  characters of `to_strip` (komira/_text.py);
- `cat(others, sep, na_rep)` of Series of the same frame, missing where an
  operand is unless `na_rep` stands in for it;
- `get(i)` of a Series of lists, as `split` returns, counted from 0;
- `split(pat)` of a text separator: a list per row, or with
  `expand=True` and `n` the frame of the first `n` pieces and the rest,
  columns "0" to `n` (always `n + 1` of them, missing past a row's last
  piece, where pandas drops a column no row reaches);
- `partition(sep)`: the frame of the text before the first `sep`, `sep`
  and the text after it, columns "0", "1" and "2".

The verbs built on a regular expression (`contains`, `match`, `fullmatch`,
`replace(regex=True)`, `extract`, `strip`, `split`, `partition`) read their
input as the engine does, a column: over a computed Series (`s.str.lower()`)
the frame is refused at the terminal; assign the computed column first.

`.dt` builds `year`, `quarter`, `month`, `day`, `dayofweek` (Monday is 0),
`dayofyear` of a timestamp or a date, `hour`, `minute`, `second` and
`microsecond` (the part of the second, as pandas) of a timestamp only, each int64;
`day_name()` and `month_name()` of a timestamp or a date, the English name
('Monday', 'October') as a string; `floor(freq)` of a timestamp to one fixed
unit; and `date`, the day of a timestamp as a date32 (a date32 Series is its
own `date`).

`s.dt` of a duration column (`b - a` of two dates or two timestamps) is a
`TimedeltaMethods`: `days`, the whole days rounded toward minus infinity as
pandas' `Timedelta.days` is (-0.5 s is -1 day), int64, and `total_seconds()`,
the length in seconds, float64 (komira/_dates.py builds both).

`.struct` builds `field(name_or_index)`, one field of each struct value, by its
name or its position among the struct's fields, as pandas'
`Series.struct.field` takes it; a missing struct gives a missing value. A name
the struct does not have raises `KeyError`, a position out of range
`IndexError`, each listing the fields.

Arguments pandas has that this release cannot honour raise
`UnsupportedOperation` at the call and name what to write instead. A method
the accessor lacks raises `AttributeError` with the message of its row in
komira/_refusals.py (`STRING`, `DATETIME`, `TIMEDELTA`), or Python's own for a name in no
row; no attribute can be set; `dir` lists the defined methods only.
"""

from __future__ import annotations

import re
from typing import TYPE_CHECKING

from . import _dates, _ops, _refusals, _text, _windows
from ._errors import UnsupportedOperation

if TYPE_CHECKING:
    from ._frame import DataFrame
    from ._series import Series

__all__ = [
    "DatetimeMethods",
    "StringMethods",
    "StructMethods",
    "TimedeltaMethods",
    "accessor_message",
    "is_datetimelike",
    "is_string",
    "is_struct",
    "is_timedelta",
]


def is_string(dtype: str) -> bool:
    """Whether a column of the Arrow type `dtype` has the `.str` accessor."""
    return dtype in ("string", "large_string")


def is_datetimelike(dtype: str) -> bool:
    """Whether a column of the Arrow type `dtype` has the `.dt` accessor."""
    return dtype == "date32" or dtype.startswith("timestamp")


def is_string_list(dtype: str, item: str | None) -> bool:
    """Whether a column of the Arrow type `dtype` whose list items are of the
    Arrow type `item` (None when it is no list) has the `.str` accessor: a
    list of strings, as `str.split` returns."""
    return dtype == "list" and item is not None and is_string(item)


def is_struct(dtype: str) -> bool:
    """Whether a column of the Arrow type `dtype` has the `.struct` accessor."""
    return dtype == "struct"


def is_timedelta(dtype: str) -> bool:
    """Whether a column of the Arrow type `dtype` has the timedelta `.dt`."""
    return _dates.is_duration(dtype)


def accessor_message(name: str, dtype: str) -> str:
    """The `AttributeError` message of `.str`, `.dt` or `.struct` on a Series of `dtype`."""
    if name == "str":
        return f"Can only use .str accessor with string values, not {dtype}"
    if name == "struct":
        return f"Can only use .struct accessor with struct values, not {dtype}"
    return f"Can only use .dt accessor with datetimelike values, not {dtype}"


def _check_bool(value: object, name: str, verb: str) -> None:
    if not isinstance(value, bool):
        raise TypeError(f"{verb}: {name} must be a bool, not {type(value).__name__}")


def _check_text(value: object, name: str, verb: str) -> None:
    if not isinstance(value, str):
        raise TypeError(f"{verb}: {name} must be a str, not {type(value).__name__}")


def _check_int(value: object, name: str, verb: str) -> None:
    if isinstance(value, bool) or not isinstance(value, int):
        raise TypeError(f"{verb}: {name} must be an int, not {type(value).__name__}")


def _check_na(na: object, verb: str) -> None:
    if na is not None:
        raise UnsupportedOperation(
            f"{verb}(na={na!r}) would give a chosen value for a missing value, and a komira result stays "
            "missing there: leave na out, and a filter df[cond] drops the rows where it is missing"
        )


def _check_flags(flags: object, verb: str, spelling: str) -> None:
    _check_int(flags, "flags", verb + "()")
    if flags != 0:
        raise UnsupportedOperation(f"{verb}(flags={flags!r}) is not supported: {spelling}")


_NO_FLAGS = "the engine's regular expressions take no Python flags"
_FLAGS_WITH_CASE = f"{_NO_FLAGS}; pass case=False to ignore case"


class _Accessor:
    """What the accessors share: the Series they work on, and the attribute
    rules."""

    __slots__ = ("_series",)

    def __init__(self, *args: object, **kwargs: object) -> None:
        raise TypeError('an accessor is taken from a Series: s.str, s.dt or s.struct')

    @classmethod
    def _of(cls, series: Series) -> _Accessor:
        out = object.__new__(cls)
        object.__setattr__(out, "_series", series)
        return out

    def _child(self) -> _ops.Node:
        """The node of the Series, once it is known to be current."""
        self._series._check_current()
        return self._series._node

    def _derive(self, node: _ops.Node) -> Series:
        return self._series._derive(node)

    def _frame(self, columns: tuple[tuple[str, _ops.Node], ...]) -> DataFrame:
        """The frame of `columns`, expressions over the Series' frame, over
        its rows; `df[[...]] = ` takes it back into that frame."""
        series = self._series
        frame = series._frame
        names = tuple(name for name, _ in columns)
        plan = _ops.select(_windows.project_plan(frame._plan, columns, series._windows), names)
        out = frame._ordered(plan, lambda keys: False)
        out._pieces = (frame, frame._generation, tuple(node for _, node in columns), series._windows)
        return out

    _TABLE: dict[str, str] = {}

    def __getattr__(self, name: str) -> object:
        message = None if name.startswith("_") else _refusals.refused(self._TABLE, name)
        if message is None:
            message = f"'{type(self).__name__}' object has no attribute '{name}'"
        raise AttributeError(message, name=name, obj=self)

    def __setattr__(self, name: str, value: object) -> None:
        raise AttributeError(
            f"cannot set the attribute '{name}' of a komira {type(self).__name__}: "
            "an accessor is part of a plan and does not change",
            name=name,
            obj=self,
        )

    def __dir__(self) -> list[str]:
        return sorted(n for n in dir(type(self)) if not n.startswith("_"))

    def __repr__(self) -> str:
        return f"<komira.{type(self).__name__}>"


class StringMethods(_Accessor):
    """`s.str` of a string Series, or of a Series of lists of strings, which
    only `get` reads."""

    __slots__ = ()
    _TABLE = _refusals.STRING

    def _child(self) -> _ops.Node:
        node = super()._child()
        if self._series._type == "list":
            raise UnsupportedOperation(
                "this Series holds lists of strings, and of the .str methods only str.get(i) reads a list: "
                "take one piece with str.get(i), or work on the strings before str.split"
            )
        return node

    def lower(self) -> Series:
        """Each string in lower case (Unicode-aware)."""
        return self._derive(_ops.StringFn("lower", self._child()))

    def upper(self) -> Series:
        """Each string in upper case (Unicode-aware)."""
        return self._derive(_ops.StringFn("upper", self._child()))

    def len(self) -> Series:
        """The number of characters of each string, an int64 Series."""
        return self._derive(_ops.StringFn("length", self._child()))

    def _affix(self, op: str, verb: str, pat: object, na: object) -> Series:
        child = self._child()
        if isinstance(pat, tuple):
            raise UnsupportedOperation(
                f"{verb}() of a tuple of {'prefixes' if op == 'starts_with' else 'suffixes'} is not supported: "
                f"combine one {verb}() per value with |"
            )
        _check_text(pat, "pat", f"{verb}()")
        _check_na(na, verb)
        return self._derive(_ops.StringOp(op, child, pat))

    def startswith(self, pat: str, na: object = None) -> Series:
        """Whether each string starts with the str `pat`."""
        return self._affix("starts_with", "str.startswith", pat, na)

    def endswith(self, pat: str, na: object = None) -> Series:
        """Whether each string ends with the str `pat`."""
        return self._affix("ends_with", "str.endswith", pat, na)

    def contains(
        self, pat: str, case: bool = True, flags: int = 0, na: object = None, regex: bool = True
    ) -> Series:
        """Whether each string contains `pat`: a regular expression found
        anywhere in it (`regex=True`), or the text itself (`regex=False`)."""
        verb = "str.contains"
        child = self._child()
        _check_text(pat, "pat", f"{verb}()")
        _check_bool(case, "case", f"{verb}()")
        _check_flags(flags, verb, _FLAGS_WITH_CASE)
        _check_na(na, verb)
        _check_bool(regex, "regex", f"{verb}()")
        if not regex:
            if not case:
                raise UnsupportedOperation(
                    "str.contains(case=False, regex=False) is not supported: the text test is case-sensitive; "
                    "escape the text with re.escape() and use regex=True with case=False"
                )
            return self._derive(_ops.StringOp("contains", child, pat))
        return self._derive(_ops.Regexp("like", child, pat, flags="" if case else "i"))

    def match(self, pat: str, case: bool = True, flags: int = 0, na: object = None) -> Series:
        """Whether `pat`, a regular expression, matches at the start of each string."""
        verb = "str.match"
        child = self._child()
        _check_text(pat, "pat", f"{verb}()")
        _check_bool(case, "case", f"{verb}()")
        _check_flags(flags, verb, _FLAGS_WITH_CASE)
        _check_na(na, verb)
        return self._derive(_ops.Regexp("like", child, "^(?:" + pat + ")", flags="" if case else "i"))

    def fullmatch(self, pat: str, case: bool = True, flags: int = 0, na: object = None) -> Series:
        """Whether `pat`, a regular expression, matches the whole of each string."""
        verb = "str.fullmatch"
        child = self._child()
        _check_text(pat, "pat", f"{verb}()")
        _check_bool(case, "case", f"{verb}()")
        _check_flags(flags, verb, _FLAGS_WITH_CASE)
        _check_na(na, verb)
        return self._derive(_ops.Regexp("full_match", child, pat, flags="" if case else "i"))

    def replace(
        self,
        pat: str,
        repl: str,
        n: int = -1,
        case: bool | None = None,
        flags: int = 0,
        regex: bool = False,
    ) -> Series:
        """Each string with every occurrence of `pat` replaced by `repl`: the
        text itself (`regex=False`, as pandas) or a regular expression."""
        verb = "str.replace"
        child = self._child()
        _check_text(pat, "pat", f"{verb}()")
        if callable(repl):
            raise UnsupportedOperation(
                "str.replace() with a function as repl is not supported: the plan has no node that calls it; "
                "pass a str"
            )
        _check_text(repl, "repl", f"{verb}()")
        _check_int(n, "n", f"{verb}()")
        if n != -1:
            raise UnsupportedOperation(
                f"str.replace(n={n}) replaces the first n occurrences, and the engine replaces every one: use n=-1"
            )
        if case is not None:
            _check_bool(case, "case", f"{verb}()")
        _check_flags(flags, verb, _FLAGS_WITH_CASE)
        _check_bool(regex, "regex", f"{verb}()")
        if not regex:
            if case is False:
                raise UnsupportedOperation(
                    "str.replace(case=False, regex=False) is not supported: the text replacement is case-sensitive; "
                    "escape the text with re.escape() and use regex=True with case=False"
                )
            if pat == "":
                raise UnsupportedOperation(
                    "str.replace() of the empty text inserts repl between every two characters in pandas, "
                    "and the engine's replace leaves the string as it is: give a pat with a character in it"
                )
            return self._derive(_ops.StringFnN("replace", (child, _ops.Lit(pat), _ops.Lit(repl))))
        return self._derive(
            _ops.Regexp("replace", child, pat, replacement=repl, flags="gi" if case is False else "g")
        )

    def slice(self, start: int | None = None, stop: int | None = None, step: int | None = None) -> Series:
        """The characters of each string from `start` up to `stop`, counted from 0."""
        verb = "str.slice"
        child = self._child()
        for name, value in (("start", start), ("stop", stop), ("step", step)):
            if value is not None:
                _check_int(value, name, f"{verb}()")
        if step is not None and step != 1:
            raise UnsupportedOperation(f"str.slice(step={step}) is not supported: take every character, with step=None")
        for name, value in (("start", start), ("stop", stop)):
            if value is not None and value < 0:
                raise UnsupportedOperation(
                    f"str.slice({name}={value}) counts from the end of each string, which needs each value's "
                    f"length: give a {name} of 0 or more"
                )
        first = 0 if start is None else start
        length = None if stop is None else max(stop - first, 0)
        return self._derive(_ops.Substring(child, first + 1, length))

    def pad(self, width: int, side: str = "left", fillchar: str = " ") -> Series:
        """Each string padded with `fillchar` to `width` characters on the
        `side`; a string already `width` long or longer stays as it is."""
        verb = "str.pad"
        child = self._child()
        _check_int(width, "width", f"{verb}()")
        _check_text(side, "side", f"{verb}()")
        if not isinstance(fillchar, str) or len(fillchar) != 1:
            raise TypeError(f"fillchar must be a character, not {type(fillchar).__name__}")
        if side == "both":
            raise UnsupportedOperation(
                "str.pad(side='both') centres the string, which this release does not build: "
                "pad to one side with side='left' or side='right'"
            )
        if side not in ("left", "right"):
            raise ValueError(f"str.pad() side must be 'left', 'right' or 'both', not {side!r}")
        op = "lpad" if side == "left" else "rpad"
        long_enough = _ops.Compare("ge", _ops.StringFn("length", child), _ops.Lit(width))
        padded = _ops.StringFnN(op, (child, _ops.Lit(width), _ops.Lit(fillchar)))
        return self._derive(_ops.When(((long_enough, child),), padded))

    def extract(self, pat: str, flags: int = 0, expand: bool = True) -> DataFrame | Series:
        """The text of each capture group of `pat` in each string: a frame
        with a column per group (`expand=True`), named by the group's name or
        its number from "0", or the one group as a Series (`expand=False`).
        A string that does not match gives '' (the engine's regexp_extract),
        where pandas gives NaN."""
        verb = "str.extract"
        child = self._child()
        _check_text(pat, "pat", f"{verb}()")
        _check_flags(flags, verb, _NO_FLAGS)
        _check_bool(expand, "expand", f"{verb}()")
        compiled = re.compile(pat)
        groups = compiled.groups
        if expand:
            if groups == 0:
                raise ValueError("pattern contains no capture groups")
            if groups > 9:
                raise UnsupportedOperation(
                    f"str.extract() of a pattern with {groups} capture groups is not supported: "
                    "the engine extracts groups 1 to 9"
                )
            names = {number: name for name, number in compiled.groupindex.items()}
            return self._frame(
                tuple(
                    (names.get(k, str(k - 1)), _ops.Regexp("extract", child, pat, group=k))
                    for k in range(1, groups + 1)
                )
            )
        if groups != 1:
            raise UnsupportedOperation(
                f"str.extract() of a pattern with {groups} capture groups is not supported: "
                "use a pattern with exactly one, and extract each group in its own call"
            )
        return self._derive(_ops.Regexp("extract", child, pat, group=1))

    def _strip(self, side: str, verb: str, to_strip: str | None) -> Series:
        child = self._child()
        if to_strip is not None:
            _check_text(to_strip, "to_strip", f"{verb}()")
        chars = _text.PYTHON_WHITESPACE if to_strip is None else to_strip
        return self._derive(_text.strip(child, chars, side))

    def strip(self, to_strip: str | None = None) -> Series:
        """Each string without the characters of `to_strip` at either end,
        or without Python's whitespace there (`to_strip=None`)."""
        return self._strip("both", "str.strip", to_strip)

    def lstrip(self, to_strip: str | None = None) -> Series:
        """Each string without the characters of `to_strip` at its start, or
        without Python's whitespace there (`to_strip=None`)."""
        return self._strip("left", "str.lstrip", to_strip)

    def rstrip(self, to_strip: str | None = None) -> Series:
        """Each string without the characters of `to_strip` at its end, or
        without Python's whitespace there (`to_strip=None`)."""
        return self._strip("right", "str.rstrip", to_strip)

    def cat(
        self,
        others: object = None,
        sep: str | None = None,
        na_rep: str | None = None,
        join: str = "left",
    ) -> Series:
        """Each string joined with the strings of `others`, a Series or a
        list of Series of this frame, `sep` between them: missing where any
        is, unless `na_rep` stands in for a missing one. `join` changes
        nothing: the Series of one frame align row by row."""
        from ._series import Series

        verb = "str.cat()"
        series = self._series
        child = self._child()
        if others is None:
            raise UnsupportedOperation(
                "str.cat() without others joins the whole column into one str, which needs the rows: "
                "pass others, a Series or a list of Series of this frame, to join row by row"
            )
        if sep is not None:
            _check_text(sep, "sep", verb)
        if na_rep is not None:
            _check_text(na_rep, "na_rep", verb)
        if join not in ("left", "right", "outer", "inner"):
            raise ValueError(f"str.cat(): join must be 'left', 'right', 'outer' or 'inner', not {join!r}")
        listed = list(others) if isinstance(others, (list, tuple)) else [others]
        if not listed:
            raise ValueError("str.cat(): others is empty")
        operands = [child]
        windows = series._windows
        for other in listed:
            if not isinstance(other, Series):
                raise TypeError(f"{verb}: others must be a Series or a list of Series, not {type(other).__name__}")
            node, read = other._bound(series._frame)
            if not is_string(other._type):
                raise TypeError(f"{verb} joins string Series, not {other._type}")
            operands.append(node)
            windows = _windows.merged(windows, read)
        if na_rep is not None:
            operands = [_ops.When(((_ops.Unary("is_null", o), _ops.Lit(na_rep)),), o) for o in operands]
        joined: list[_ops.Node] = [operands[0]]
        for o in operands[1:]:
            if sep:
                joined.append(_ops.Lit(sep))
            joined.append(o)
        node = _ops.StringFnN("concat", tuple(joined)) if na_rep is not None else _text.concat(tuple(joined))
        return series._derive(node, windows)

    def split(
        self,
        pat: str | None = None,
        *,
        n: int | None = -1,
        expand: bool = False,
        regex: bool | None = None,
    ) -> DataFrame | Series:
        """Each string cut at the text `pat`: a Series of lists of every piece,
        or with `expand=True` and `n` a frame of the first `n` pieces and the
        rest, columns "0" to `n`, missing past a row's last piece."""
        verb = "str.split()"
        child = self._child()
        if pat is None:
            raise UnsupportedOperation(
                "str.split() with no pat splits on runs of whitespace, which this release does not build: "
                'pass the separator, as str.split(" ")'
            )
        _check_text(pat, "pat", verb)
        if pat == "":
            raise ValueError("str.split(): pat is empty")
        if regex is not None:
            _check_bool(regex, "regex", verb)
        is_regex = regex is True or (regex is None and len(pat) > 1)
        if is_regex and _text.literal_pattern(pat) != pat:
            raise UnsupportedOperation(
                f"str.split() of the regular expression {pat!r} is not supported yet: "
                "pass the separator as text with regex=False"
            )
        n = -1 if n is None else n
        _check_int(n, "n", verb)
        _check_bool(expand, "expand", verb)
        if not expand:
            if n > 0:
                raise UnsupportedOperation(
                    f"str.split(n={n}) without expand keeps the rest in the last item of each list, which "
                    "this release does not build: pass expand=True for a column per piece"
                )
            return self._derive(_text.split_list(child, pat))
        if n < 1:
            raise UnsupportedOperation(
                "str.split(expand=True) needs n=: a frame's columns are fixed before it runs, so pass the "
                "number of splits, as str.split(pat, n=1, expand=True)"
            )
        return self._frame(tuple((str(i), node) for i, node in enumerate(_text.split_pieces(child, pat, n))))

    def get(self, i: int) -> Series:
        """The item `i` of each list of a Series of lists, counted from 0, or
        from the end when `i` is negative; a list with no item `i` gives a
        missing value. A bool for `i` is refused (pandas takes it as 0 or 1). A
        Series of strings is refused, since pandas gives the `i`-th character
        there."""
        verb = "str.get"
        _check_int(i, "i", f"{verb}()")
        series = self._series
        series._check_current()
        if series._type != "list":
            raise UnsupportedOperation(
                f"{verb}() of a string Series is not supported: pandas gives the i-th character and a missing "
                f"value past the end, and str.slice(i, i + 1) gives '' past the end; {verb}(i) reads the lists "
                "str.split returns"
            )
        return self._derive(_ops.ListGet(series._node, _ops.Lit(i + 1 if i >= 0 else i)))

    def partition(self, sep: str = " ", expand: bool = True) -> DataFrame:
        """The frame of the text before the first `sep` in each string, `sep`
        and the text after it (columns "0", "1" and "2"); the string and two
        empty strings where it has no `sep`."""
        verb = "str.partition()"
        child = self._child()
        _check_text(sep, "sep", verb)
        _check_bool(expand, "expand", verb)
        if sep == "":
            raise ValueError("str.partition(): sep is empty")
        if not expand:
            raise UnsupportedOperation(
                "str.partition(expand=False) gives a tuple per row, which a komira Series does not hold: "
                "use expand=True for three columns"
            )
        return self._frame(tuple((str(i), node) for i, node in enumerate(_text.partition(child, sep))))


# The frequencies floor() takes, each one fixed unit (pandas' spellings, and
# the older aliases it still takes).
_FLOOR = {
    "D": "day",
    "h": "hour",
    "H": "hour",
    "min": "minute",
    "T": "minute",
    "s": "second",
    "S": "second",
    "ms": "millisecond",
    "L": "millisecond",
    "us": "microsecond",
    "U": "microsecond",
}
_FLOOR_LISTED = "'D', 'h', 'min', 's', 'ms' or 'us'"
# The calendar rules resample() takes, which floor() refuses as pandas does.
_CALENDAR = frozenset({"W", "W-SUN", "MS", "ME", "M"})


def _part(name: str, build, *, timestamp_only: bool = False) -> property:
    """The property `name` of `.dt`: the node `build(child)` of the Series,
    refused for a date when `timestamp_only` (a date has no time of day)."""

    def getter(self: DatetimeMethods) -> Series:
        child = self._child()
        if timestamp_only and self._series._type == "date32":
            raise UnsupportedOperation(
                f".dt.{name} reads the time of day, and a date32 column has none: use year, month and day"
            )
        return self._derive(build(child))

    getter.__name__ = name
    getter.__doc__ = f"The {name} of each value, an int64 Series."
    return property(getter)


def _extract(unit: str):
    return lambda child: _ops.Extract(unit, child)


def _microsecond(child: _ops.Node) -> _ops.Node:
    # The engine's microsecond counts the whole seconds too: 30123456 for :30.123456.
    return _ops.Arith("mod", _ops.Extract("microsecond", child), _ops.Lit(1_000_000))


def _dayofweek(child: _ops.Node) -> _ops.Node:
    # ISO day of week is 1 for Monday; pandas counts Monday as 0.
    return _ops.Arith("sub", _ops.Extract("isodow", child), _ops.Lit(1))


def _check_locale(locale: object, verb: str) -> None:
    if locale is not None:
        raise UnsupportedOperation(
            f"{verb}(locale={locale!r}) is not supported: the engine names days and months in English "
            "only; leave locale out"
        )


class DatetimeMethods(_Accessor):
    """`s.dt` of a timestamp or date32 Series."""

    __slots__ = ()
    _TABLE = _refusals.DATETIME

    year = _part("year", _extract("year"))
    quarter = _part("quarter", _extract("quarter"))
    month = _part("month", _extract("month"))
    day = _part("day", _extract("day"))
    hour = _part("hour", _extract("hour"), timestamp_only=True)
    minute = _part("minute", _extract("minute"), timestamp_only=True)
    second = _part("second", _extract("second"), timestamp_only=True)
    microsecond = _part("microsecond", _microsecond, timestamp_only=True)
    dayofweek = _part("dayofweek", _dayofweek)
    day_of_week = _part("day_of_week", _dayofweek)
    weekday = _part("weekday", _dayofweek)
    dayofyear = _part("dayofyear", _extract("dayofyear"))
    day_of_year = _part("day_of_year", _extract("dayofyear"))

    def day_name(self, locale: str | None = None) -> Series:
        """The English name of each value's weekday ('Monday' .. 'Sunday'),
        a string Series; a missing value gives a missing name."""
        child = self._child()
        _check_locale(locale, ".dt.day_name")
        return self._derive(_ops.Extract("dayname", child))

    def month_name(self, locale: str | None = None) -> Series:
        """The English name of each value's month ('January' .. 'December'),
        a string Series; a missing value gives a missing name."""
        child = self._child()
        _check_locale(locale, ".dt.month_name")
        return self._derive(_ops.Extract("monthname", child))

    @property
    def date(self) -> Series:
        """The day of each timestamp, a date32 Series (the days since
        1970-01-01 rounded toward minus infinity, so 1969-12-31 23:59 is
        1969-12-31); a date32 Series is its own date."""
        child = self._child()
        dtype = self._series._type
        if dtype == "date32":
            return self._derive(child)
        unit = _dates.timestamp_unit(dtype)
        days = _dates.floor_div(_dates.ticks(child, dtype, unit), _dates.DAY_SECONDS * _dates.TICKS[unit])
        return self._derive(_dates.as_date(days, checked=False))

    def floor(self, freq: str, ambiguous: object = "raise", nonexistent: object = "raise") -> Series:
        """Each timestamp cut down to the start of its day, hour, minute,
        second, millisecond or microsecond (one fixed unit, not a multiple)."""
        child = self._child()
        if self._series._type == "date32":
            raise UnsupportedOperation(
                ".dt.floor() cuts the time of day off a timestamp, and a date32 column has none: "
                "a date is whole days already"
            )
        if not isinstance(freq, str):
            raise TypeError(f".dt.floor() freq must be a str, not {type(freq).__name__}")
        if ambiguous != "raise" or nonexistent != "raise":
            raise UnsupportedOperation(
                ".dt.floor(ambiguous=..., nonexistent=...) is for time zones, and a komira timestamp has none: "
                "leave both at their default"
            )
        unit = _FLOOR.get(freq)
        if freq in _CALENDAR:
            raise UnsupportedOperation(
                f".dt.floor({freq!r}) cuts to a week or a month, which has no fixed length, and pandas "
                f"refuses it too: bucket the rows with df.resample({freq!r}, on=column)"
            )
        if unit is None:
            if freq[:1].isdigit():
                raise UnsupportedOperation(
                    f".dt.floor({freq!r}) cuts to a multiple of a unit, and the plan cuts to one fixed unit: "
                    f"use {_FLOOR_LISTED}"
                )
            raise UnsupportedOperation(
                f".dt.floor({freq!r}) is not a unit this release cuts to: use {_FLOOR_LISTED}"
            )
        return self._derive(_ops.Extract("trunc_" + unit, child))


class StructMethods(_Accessor):
    """`s.struct` of a struct Series."""

    __slots__ = ()

    def field(self, name_or_index: str | int) -> Series:
        """The field `name_or_index` of each struct value, by its name or by
        its position (from 0; a negative one counts from the end) among the
        struct's fields; a missing struct gives a missing value. As pandas,
        the result has the field's type."""
        child = self._child()
        names = list(self._series._field.child_names)
        listed = ", ".join(names)
        if isinstance(name_or_index, bool) or not isinstance(name_or_index, (str, int)):
            raise TypeError(
                f".struct.field() takes a field name or position, not {type(name_or_index).__name__}"
            )
        if isinstance(name_or_index, int):
            if not -len(names) <= name_or_index < len(names):
                raise IndexError(
                    f".struct.field({name_or_index}) is out of range: the struct has {len(names)} "
                    f"fields: {listed}"
                )
            name = names[name_or_index]
        else:
            name = name_or_index
            if name not in names:
                raise KeyError(f"the struct has no field named '{name}'; its fields are: {listed}")
        return self._derive(_ops.StructField(child, name))


class TimedeltaMethods(_Accessor):
    """`s.dt` of a duration Series, the difference of two dates or two
    timestamps."""

    __slots__ = ()
    _TABLE = _refusals.TIMEDELTA

    def _ticks(self) -> tuple[_ops.Node, str]:
        dtype = self._series._type
        unit = _dates.duration_unit(dtype)
        return _dates.ticks(self._child(), dtype, unit), unit

    @property
    def days(self) -> Series:
        """The whole days of each duration, rounded toward minus infinity as
        pandas' `Timedelta.days` is (-0.5 s is -1), an int64 Series."""
        count, unit = self._ticks()
        return self._derive(_dates.floor_div(count, _dates.DAY_SECONDS * _dates.TICKS[unit]))

    def total_seconds(self) -> Series:
        """The length of each duration in seconds, a float64 Series."""
        count, unit = self._ticks()
        return self._derive(_ops.Arith("div", _ops.Cast(count, "float64"), _ops.Lit(float(_dates.TICKS[unit]))))
