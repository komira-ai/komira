"""`Expr.map_elements` and `Expr.map_batches`: the column of a Python function
over an expression (docs/design/dataframe_surface_verbs.md, `udf_map`), with
polars' argument names.

The call is a `UdfCall` of the function's captured spec (komira/_capture) on
the expression's node, the call `Series.map` builds (komira/_series_map.py);
the plan carries the function as a `UdfRef`, and the engine calls it in the
komira/python runtime's worker processes when the frame runs. The engine runs
a call that is a whole column of `with_columns` or `select`: a call inside
another expression or in a filter is refused when the frame runs, with
`LOWERING_UDF_UNSERVED`. The output name is the expression's, as in polars.

- `function` is a plain function, declared here as a `komira.udf` of the kind
  the verb calls (`scalar` for `map_elements`, `map_batches_column` for
  `map_batches`), or a `komira.udf` of that kind. Either is defined at the top
  level of a `.py` module: a lambda, a nested function and a function of
  `__main__` are refused by the capture with `UDF_CAPTURE_UNSUPPORTED`. The
  function is captured when the verb is called, so a refusal comes there.
- `return_dtype` is a dtype name or a `pyarrow.DataType` (komira.pl has no
  polars dtype objects; the names are `komira.udf`'s); without it the type is
  the function's return hint, and with neither the capture refuses with
  `UDF_RETURN_TYPE_MISSING`. A `komira.udf` carries its own type and takes
  none here.
- `map_elements(skip_nulls=True)` gives a null for a null without a call
  (`null_mode="propagate"`), and `skip_nulls=False` calls the function with
  None (`"manual"`), as polars does. A `komira.udf` says that with its own
  `null_mode`, and `skip_nulls` must agree with it.
- `map_batches` calls the function with each batch of the column as a
  `pyarrow.Array`, nulls included (`null_mode="manual"`; a `komira.udf` keeps
  its own), and it returns an array of the same length. polars calls it once
  with the whole column as a polars Series unless `is_elementwise=True`; the
  engine hands the function the column in batches, so only
  `is_elementwise=True`, where the two give the same answer, is taken, and the
  default is refused by name rather than answered per batch.
- Refused by name: `strategy="threading"` (polars' other strategy: the
  workers are processes), `pass_name=True`, `returns_scalar=True` and
  `agg_list=True` (they shape a function of groups in `group_by().agg()`),
  the function of an aggregate, a `komira.udf` of the other verb's kind, and a
  `row` or `map_batches_frame` function. A strategy polars does not have is a
  `ValueError`, and a flag that is not a bool a `TypeError`.
"""

from __future__ import annotations

from komira._errors import UnsupportedOperation

# The strategies polars' `map_elements` takes.
_STRATEGIES = ("thread_local", "threading")

# What each verb calls its function with, for the messages.
_GIVEN = {"map_elements": "one value", "map_batches": "one array"}

# The verb that calls each column kind of `komira.udf`.
_VERB_OF = {"scalar": "map_elements(f)", "map_batches_column": "map_batches(f, is_elementwise=True)"}

# What the polars flags refused here shape: a function of groups.
_GROUPS = "it shapes a function of groups in group_by().agg(), which komira.pl does not run"


def _name(fn: object) -> str:
    return getattr(fn, "__qualname__", None) or repr(fn)


def _flag(verb: str, name: str, value: object) -> None:
    if not isinstance(value, bool):
        raise TypeError(f"{verb}: {name} must be a bool, not {type(value).__name__}")


def _refuse_true(verb: str, name: str, value: object, why: str) -> None:
    _flag(verb, name, value)
    if value:
        raise UnsupportedOperation(f"{verb}({name}=True) is not supported: {why}")


def _dtype(verb: str, return_dtype: object) -> str | None:
    """`return_dtype` as the dtype text `komira.udf` checks, or None."""
    if return_dtype is None or isinstance(return_dtype, str):
        return return_dtype
    if type(return_dtype).__module__.split(".")[0] == "pyarrow":
        return str(return_dtype)
    raise TypeError(f"{verb}: return_dtype is a dtype name or a pyarrow.DataType, not {type(return_dtype).__name__}")


def _declared(verb: str, kind: str, function: object, return_dtype: str | None, null_mode: str, agree):
    """The captured `komira.udf` of `function` for `verb`, which calls the
    `kind` of function, or the refusal. A plain function is declared with
    `return_dtype` and `null_mode`; a `komira.udf` must be of `kind`, takes no
    `return_dtype`, and `agree(udf, name)` checks its null mode."""
    from komira._capture import Udf, udf
    from komira._series_map import check_one_argument

    if not callable(function):
        raise TypeError(f"{verb} takes a function, not a {type(function).__name__}")
    if isinstance(function, Udf):
        name = _name(function._fn)
        declared = function._declaration.kind
        if declared in ("row", "map_batches_frame"):
            raise UnsupportedOperation(
                f"{verb}(f) calls f on the values of one expression, and `{name}()` is a {declared} function, "
                "which reads columns of the frame: no verb runs a row or map_batches_frame function yet"
            )
        if declared != kind:
            raise UnsupportedOperation(
                f"{verb}(f) calls f with {_GIVEN[verb]}, and `{name}()` is a {declared} function: "
                f"give it to {_VERB_OF[declared]}"
            )
        if return_dtype is not None:
            raise UnsupportedOperation(
                f"{verb}(f, return_dtype=...) is for a plain function: `{name}()` is a komira.udf, which carries "
                "its return type; drop return_dtype=, or declare it with @komira.udf(return_dtype=...)"
            )
        agree(function, name)
        fn = function
    else:
        name = _name(function)
        fn = udf(function, kind=kind, return_dtype=return_dtype, null_mode=null_mode)
    fn.spec()
    check_one_argument(fn._fn, name, f"{verb}(f)", _GIVEN[verb])
    return fn


def _call(expr, fn):
    """The `Expr` of the call of `fn` on `expr`, under `expr`'s name."""
    from ._expr import Expr

    inner = expr
    return Expr(lambda s: fn.expr(inner._lower(s)), expr._name, False)


def _no_aggregate(expr, verb: str) -> None:
    if expr._has_agg:
        raise UnsupportedOperation(
            f"{verb}: '{expr._name}' is an aggregate, and a function of an aggregate's value is not supported; "
            "compute the aggregate into a column of a frame first, and give the function that column"
        )


def map_elements(expr, function, return_dtype, skip_nulls, pass_name, strategy, returns_scalar):
    """`expr.map_elements(...)` (see the module's doc)."""
    verb = "map_elements"
    _no_aggregate(expr, verb)
    _flag(verb, "skip_nulls", skip_nulls)
    _refuse_true(verb, "pass_name", pass_name, _GROUPS)
    _refuse_true(verb, "returns_scalar", returns_scalar, _GROUPS)
    if not isinstance(strategy, str) or strategy not in _STRATEGIES:
        raise ValueError(f"{verb}: strategy {strategy!r} is not supported; polars takes 'thread_local' or 'threading'")
    if strategy == "threading":
        raise UnsupportedOperation(
            f"{verb}(strategy='threading') is not supported: the engine calls the function in worker processes, "
            "not threads; leave strategy='thread_local'"
        )
    dtype = _dtype(verb, return_dtype)

    def agree(fn, name):
        mode = fn._declaration.null_mode
        if skip_nulls and mode == "manual":
            raise UnsupportedOperation(
                f"{verb}(f, skip_nulls=True) gives a null for a null without a call, and `{name}()` is a komira.udf "
                "with null_mode='manual', which is called with None: pass skip_nulls=False, or declare it "
                "null_mode='propagate'"
            )
        if not skip_nulls and mode == "propagate":
            raise UnsupportedOperation(
                f"{verb}(f, skip_nulls=False) calls f with None for a null, and `{name}()` is a komira.udf with "
                "null_mode='propagate', which gives a null without a call: pass skip_nulls=True, or declare it "
                "null_mode='manual'"
            )

    null_mode = "propagate" if skip_nulls else "manual"
    return _call(expr, _declared(verb, "scalar", function, dtype, null_mode, agree))


def map_batches(expr, function, return_dtype, agg_list, is_elementwise, returns_scalar):
    """`expr.map_batches(...)` (see the module's doc)."""
    verb = "map_batches"
    _no_aggregate(expr, verb)
    _refuse_true(verb, "agg_list", agg_list, _GROUPS)
    _refuse_true(verb, "returns_scalar", returns_scalar, _GROUPS)
    _flag(verb, "is_elementwise", is_elementwise)
    if not is_elementwise:
        raise UnsupportedOperation(
            f"{verb}(f) without is_elementwise=True calls f once with the whole column in polars, and the engine "
            "calls f with the column in batches: pass is_elementwise=True when f maps each value on its own, "
            "where the answers are the same; a function of the whole column is not supported"
        )
    dtype = _dtype(verb, return_dtype)
    return _call(expr, _declared(verb, "map_batches_column", function, dtype, "manual", lambda fn, name: None))
