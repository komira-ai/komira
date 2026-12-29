"""The dtype argument of `astype` and the cast node it builds
(docs/design/dataframe_surface_verbs.md, "dtypes").

`parse_dtype` turns what a user writes into the name of one Arrow type, and
`cast_node` wraps an expression node in the cast to it. Both skins' verbs call
them, so a column and a Series are cast by the same rules. A cast is never a
`try_cast`: a value that does not convert is the engine's error at the
terminal, not a missing value. A string cast to int32, int64, float32 or
float64 reads the text as pandas does, with Python's `int()` and `float()`
(`_text_numbers.py`), not as SQL `CAST` does.

A dtype is one of:

- the names `bool`, `int8` .. `int64`, `uint8` .. `uint64`, `float32`,
  `float64`, `string` and `binary`;
- pandas' spellings `"Int8"` .. `"Int64"`, `"UInt8"` .. `"UInt64"`,
  `"Float32"`, `"Float64"`, `"boolean"` and `"str"`, the builtins `bool`,
  `int` (int64), `float` (float64) and `str` (string), and pandas' names of the
  Arrow date, `"date32[pyarrow]"`, `"date32[day][pyarrow]"` and
  `pd.ArrowDtype(pa.date32())` (recognised by its class's module and its text);
- a pyarrow `DataType` of one of those types (`pa.int64()`, `pa.float32()`
  spelled `float`, `pa.float64()` spelled `double`, `pa.string()`,
  `pa.utf8()`, `pa.binary()`), recognised by its class's module and its text,
  so pyarrow is not imported here.

A bare `"date32"` and `pa.date32()` raise pandas' own `TypeError` (pandas
3.0.6: "data type 'date32' not understood", "Cannot interpret
'DataType(date32[day])' as a data type"). `"object"`, `"category"` and any other pyarrow type
raise `UnsupportedOperation` naming it; any other text or object raises
`TypeError`.

A string column cast to the date reads text as pandas does for
`date32[pyarrow]`, which casts through pyarrow: exactly `YYYY-MM-DD`, a real
date of years 0000 to 9999, and nothing else (no surrounding spaces, no
one-digit month or day, no time of day). A missing value stays missing, and
any other text fails the query naming it. The cast node says so in the plan
(`_iso_date_cast`): a value that is not ten characters of that shape is
turned into text the engine's date cast cannot read, so it raises; a value of
that shape is cast as it is, where DuckDB's grammar and pyarrow's agree on
every value and on every invalid date.
"""

from __future__ import annotations

from . import _ops, _text_numbers
from ._errors import UnsupportedOperation

__all__ = ["cast_node", "check_astype_args", "parse_dtype"]

# The types a cast can name, in the order the messages list them.
_NAMES = (
    "bool",
    "int8",
    "int16",
    "int32",
    "int64",
    "uint8",
    "uint16",
    "uint32",
    "uint64",
    "float32",
    "float64",
    "string",
    "binary",
)
_LISTED = ", ".join(_NAMES) + ", date32[pyarrow]"

# The types Cast names by its primitive target; the others by an Arrow type.
_ARROW_ONLY = frozenset({"string", "binary", "date32"})

_PANDAS = {
    "Int8": "int8",
    "Int16": "int16",
    "Int32": "int32",
    "Int64": "int64",
    "UInt8": "uint8",
    "UInt16": "uint16",
    "UInt32": "uint32",
    "UInt64": "uint64",
    "Float32": "float32",
    "Float64": "float64",
    "boolean": "bool",
    "str": "string",
    "date32[pyarrow]": "date32",
    "date32[day][pyarrow]": "date32",
}

# The text of a `pd.ArrowDtype` this module takes, and the type it names.
_PANDAS_ARROW = {"date32[day][pyarrow]": "date32"}

# The shape pyarrow's cast of text to date32 accepts: ten characters, digits
# and two dashes (arrow::internal::ParseYYYY_MM_DD).
_ISO_DATE = "[0-9]{4}-[0-9]{2}-[0-9]{2}"

# What a value that is not of that shape becomes before the engine's date
# cast reads it: the cast cannot read it (it starts with a letter), so the
# query fails with the value in the message.
_NOT_ISO_DATE = "date32[pyarrow] reads text as YYYY-MM-DD only, as pandas does, and this value is not: "

# The text of a pyarrow type (`str(pa.float32())` is "float") and the type it names.
_PYARROW = {
    "bool": "bool",
    "int8": "int8",
    "int16": "int16",
    "int32": "int32",
    "int64": "int64",
    "uint8": "uint8",
    "uint16": "uint16",
    "uint32": "uint32",
    "uint64": "uint64",
    "float": "float32",
    "double": "float64",
    "string": "string",
    "utf8": "string",
    "binary": "binary",
}

_BUILTINS = ((bool, "bool"), (int, "int64"), (float, "float64"), (str, "string"))


def parse_dtype(dtype: object, verb: str) -> str:
    """The name of the Arrow type `dtype` means, for the verb `verb` (named in
    the messages), or the error the module docstring lists."""
    if isinstance(dtype, str):
        if dtype in _PANDAS:
            return _PANDAS[dtype]
        if dtype in _NAMES:
            return dtype
        if dtype == "date32":
            raise TypeError(
                "data type 'date32' not understood: pandas names the Arrow date "
                "'date32[pyarrow]' or pd.ArrowDtype(pa.date32())"
            )
        if dtype in ("object", "category"):
            raise _no_arrow_type(verb, repr(dtype))
        raise TypeError(
            f"data type {dtype!r} not understood: {verb}() takes {_LISTED}, "
            "a pandas spelling such as 'Int64', or a pyarrow type"
        )
    if dtype is object:
        raise _no_arrow_type(verb, "object")
    for builtin, name in _BUILTINS:
        if dtype is builtin:
            return name
    if type(dtype).__module__.startswith("pandas") and str(dtype) in _PANDAS_ARROW:
        return _PANDAS_ARROW[str(dtype)]
    if type(dtype).__module__.startswith("pyarrow"):
        text = str(dtype)
        if text == "date32[day]":
            raise TypeError(
                "Cannot interpret 'DataType(date32[day])' as a data type: pandas names the Arrow date "
                "'date32[pyarrow]' or pd.ArrowDtype(pa.date32())"
            )
        if text in _PYARROW:
            return _PYARROW[text]
        raise UnsupportedOperation(
            f"{verb}() cannot cast to the Arrow type {text}: it casts to {_LISTED}"
        )
    raise TypeError(
        f"{verb}() takes a dtype name or a pyarrow type, not a {type(dtype).__name__}: it casts to {_LISTED}"
    )


def _no_arrow_type(verb: str, written: str) -> UnsupportedOperation:
    return UnsupportedOperation(
        f"{verb}({written}) names no one Arrow type, and a komira column has exactly one: "
        f"cast to one of {_LISTED}"
    )


def check_astype_args(copy: object, errors: object, verb: str) -> None:
    """The `copy` and `errors` arguments of `astype`: `copy` is None or a bool
    and changes nothing; `errors` is "raise"; "ignore" is refused because it
    returns the column uncast when a value fails to convert, which a plan
    cannot decide before it runs."""
    if copy is not None and not isinstance(copy, bool):
        raise TypeError(f"{verb}() copy must be a bool or None, not a {type(copy).__name__}")
    if errors == "raise" and isinstance(errors, str):
        return
    if errors == "ignore" and isinstance(errors, str):
        raise UnsupportedOperation(
            f'{verb}(errors="ignore") would return the column uncast when a value does not convert, '
            "which a plan cannot decide before it runs: use errors=\"raise\", the default"
        )
    raise ValueError(
        f"Expected value of kwarg 'errors' to be one of ['raise', 'ignore']. Supplied value is {errors!r}"
    )


def cast_node(node: _ops.Node, current: str, dtype: object, verb: str) -> _ops.Node | None:
    """`node`, of the Arrow type `current`, cast to `dtype`; None when it has
    that type already."""
    target = parse_dtype(dtype, verb)
    if current == target:
        return None
    if target == "date32" and current in ("string", "large_string"):
        return _iso_date_cast(node)
    if target in _ARROW_ONLY:
        return _ops.Cast(node, None, arrow=target)
    if current in _text_numbers.STRINGS and target in _text_numbers.NUMBERS:
        return _text_numbers.pandas_cast(node, target)
    return _ops.Cast(node, target)


def _iso_date_cast(node: _ops.Node) -> _ops.Node:
    """`node`, a string, cast to date32 as pandas' `astype("date32[pyarrow]")`
    does (the module docstring): a missing value stays missing; a value that
    is not ten characters of `YYYY-MM-DD` is prefixed with `_NOT_ISO_DATE`, so
    the engine's date cast fails naming it."""
    not_iso = _ops.BoolOp(
        "and",
        _ops.Unary("is_not_null", node),
        _ops.Unary("not", _ops.Regexp("full_match", node, _ISO_DATE)),
    )
    text = _ops.When(((not_iso, _ops.StringFnN("concat", (_ops.Lit(_NOT_ISO_DATE), node))),), node)
    return _ops.Cast(text, None, arrow="date32")
