"""`Series.map(f)` and `Series.apply(func)`: the column of a Python function
over a Series (docs/design/dataframe_surface_verbs.md, `udf_map`).

The call is a `UdfCall` of the function's captured spec (komira/_capture) on
the Series' expression. `df.assign(name=s.map(f))` or `df["name"] = s.map(f)`
makes it a column of the frame; the plan carries the function as a `UdfRef`,
and the engine calls it in the komira/python runtime's worker processes when
the frame runs (komira/_udf_runtime.py).

- `f` is a `komira.udf` of the `scalar` kind (called with each value) or the
  `map_batches_column` kind (called with Arrow arrays of the values), or a
  plain function, which is declared here as a `scalar` `komira.udf` with the
  defaults. Either is defined at the top level of a `.py` module; anything
  else is refused by the capture with `UDF_CAPTURE_UNSUPPORTED`.
- `na_action` is pandas': for a plain function, None calls it with every
  value, a null as None (`null_mode="manual"`), and "ignore" gives a null for
  a null without calling it (`null_mode="propagate"`). A `komira.udf` carries
  its own `null_mode`, so it takes no `na_action`.
- Refused by name: a dict, a Series or another value that is not a function
  (pandas looks values up in them), a `row` or `map_batches_frame` function
  (they read columns of the frame, not the values of one Series, and no verb
  runs them yet), and a function that cannot be called with one argument.

`Series.apply(func)` is pandas' (3.0.6, pandas/core/apply.py, `SeriesApply`):
with `by_row="compat"`, its default, a function is called on each value as
`Series.map(func)` calls it, a null included, so here it is `map(func)` with
`na_action=None`, and its messages name `Series.apply`: a plain function is
called with None for a null (pandas gives NaN in a float column), and a
`komira.udf` follows its own `null_mode` (under the default "propagate" it is
not called for a null, where pandas calls it with NaN). Refused by name: what
pandas does not call on each value (a str, which pandas looks up as a method
name, a list or a dict of functions, which it aggregates with, and
`by_row=False`, which calls the function with the whole Series), and `args`
or keyword arguments, which pandas passes to the function after the value:
the plan's call passes the value alone. `by_row` other than "compat" and
False is a `ValueError` with the message of pandas' `agg`, where pandas'
`apply` fails an assertion.

The engine runs a call that is a whole column of a projection: a call inside
another expression (`s.map(f) + 1`) or in a filter is refused by the engine
when the frame runs, with `LOWERING_UDF_UNSERVED`.
"""

from __future__ import annotations

import inspect

from . import _ops
from ._capture import Udf, udf
from ._errors import UnsupportedOperation

# The kinds a call on one Series' values takes.
_KINDS = ("map_batches_column", "scalar")

# pandas' na_action to the null mode of a plain function.
_NULL_MODES = {None: "manual", "ignore": "propagate"}


def _name(fn: object) -> str:
    return getattr(fn, "__qualname__", None) or repr(fn)


def check_one_argument(fn: object, name: str, verb: str = "Series.map(f)", what: str = "one value") -> None:
    """A `TypeError` unless `fn`, a plain function the capture took (so its
    hints resolve and its signature reads), can be called with one positional
    argument; `verb` calls it with `what` (komira.pl's `map_elements` and
    `map_batches` say theirs)."""
    signature = inspect.signature(fn)
    try:
        signature.bind(None)
    except TypeError:
        raise TypeError(
            f"{verb} calls `{name}{signature}` with {what}, and it cannot be called with one argument"
        ) from None


def map_call(node: _ops.Node, arg: object, na_action: object, verb: str = "Series.map") -> _ops.UdfCall:
    """The call of `arg` on `node`, the expression of the Series mapped, or
    the refusal; `verb` is the verb its messages name."""
    if not callable(arg):
        raise UnsupportedOperation(
            f"Series.map(arg) takes a function, not a {type(arg).__name__}: a lookup of the values in a dict or a "
            "Series is not supported; replace(to_replace, value) puts values where listed ones are"
        )
    if not (na_action is None or (isinstance(na_action, str) and na_action == "ignore")):
        raise ValueError(f"na_action must either be 'ignore' or None, {na_action!r} was passed")
    if isinstance(arg, Udf):
        fn = arg
        name = _name(arg._fn)
        if na_action is not None:
            raise UnsupportedOperation(
                f"Series.map(f, na_action={na_action!r}) is for a plain function: `{name}()` is a komira.udf, "
                "whose null_mode= says what a null gives (null_mode='propagate': a null, without a call)"
            )
    else:
        name = _name(arg)
        fn = udf(arg, null_mode=_NULL_MODES[na_action])
    kind = fn._declaration.kind
    if kind not in _KINDS:
        raise UnsupportedOperation(
            f"{verb}(f) calls f on the values of one Series, and `{name}()` is a {kind} function, which reads "
            "columns of the frame: no verb runs a row or map_batches_frame function yet"
        )
    fn.spec()
    check_one_argument(fn._fn, name, f"{verb}(f)")
    return fn.expr(node)


def apply_call(
    node: _ops.Node, func: object, args: object, by_row: object, kwargs: dict[str, object]
) -> _ops.UdfCall:
    """The call of `func` on `node`, the expression of the Series applied, as
    pandas' `Series.apply(func, args, by_row=by_row, **kwargs)` calls it, or
    the refusal."""
    if not (by_row is False or (isinstance(by_row, str) and by_row == "compat")):
        raise ValueError(f"by_row={by_row} not allowed")
    if isinstance(func, str):
        raise UnsupportedOperation(
            f"Series.apply({func!r}) names a method, which pandas calls on the Series: call the method itself, "
            f"as s.{func}(), or give a function"
        )
    if isinstance(func, (dict, list, tuple)):
        raise UnsupportedOperation(
            f"Series.apply(func) takes one function, not a {type(func).__name__} of them, which pandas aggregates "
            "with: apply each function to make a column of its own, as df.assign(a=s.apply(f), b=s.apply(g))"
        )
    if not callable(func):
        raise UnsupportedOperation(f"Series.apply(func) takes a function, not a {type(func).__name__}")
    name = _name(func._fn if isinstance(func, Udf) else func)
    if by_row is False:
        raise UnsupportedOperation(
            f"Series.apply(func, by_row=False) calls `{name}()` with the whole Series, and the engine calls a "
            "Python function on each value: leave by_row='compat'"
        )
    if not (isinstance(args, (tuple, list)) and len(args) == 0) or kwargs:
        raise UnsupportedOperation(
            f"Series.apply(func, args=..., **kwargs) calls `{name}()` with more than the value, and the engine "
            "calls it with the value alone: give a function of the value alone, defined at the top level of a "
            ".py module"
        )
    return map_call(node, func, None, "Series.apply")


def refuse_udf_value(value: object, verb: str) -> None:
    """Refuses a `komira.udf` given to `verb` as a function of the frame
    (`assign(name=f)`, `df[f]`), which would call the user's function with
    the frame: the column of a UDF is `df["column"].map(f)`."""
    if isinstance(value, Udf):
        raise UnsupportedOperation(
            f"{verb} calls a function with the frame, and `{_name(value._fn)}()` is a komira.udf, which the engine "
            'calls on the values of a column: give the column of it, as df["column"].map(f)'
        )
