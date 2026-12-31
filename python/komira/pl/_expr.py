"""`Expr`, the polars-shaped expression, and the functions that make one:
`col`, `lit`, `when` and `len`.

An `Expr` names columns but no frame. It holds how to lower itself to a node of
the private tree (komira._ops) against a frame's `Scope`, the output name
polars gives it, and whether it holds an aggregate. A verb of `LazyFrame`
lowers it; nothing here builds or reads SQL text.

The output name is polars' (rules section 8, ruling 12): an alias, else the
name of the leftmost column or function of the expression, `literal` for a
literal and `len` for `len()`.

The types are polars 1.44.2's where the engine can give them (komira/pl/
_types.py): a sum keeps polars' type for a signed or a float input, `mean`,
`median`, `quantile`, `std` and `var` of a Float32 are Float32, an int
literal beside an Int32 column gives an Int32, and a bare int literal is an
Int32. A count, `len()` and `str.len_chars()` are Int64 where polars gives
UInt32, as is the sum of a boolean or a UInt32 column. The sum of no values
is 0 (ruling 10). `/` is true division, and `//` and `%` floor as Python does
(ruling 9). `quantile` takes polars' methods "nearest" (polars' default),
"lower", "higher", "midpoint" and "linear", and answers as polars does; any
other interpolation is refused by name.
"""

from __future__ import annotations

import builtins
import datetime
import decimal

from komira import _text
from komira._duration import duration_ticks
from komira._errors import UnsupportedOperation
from komira._ops import (
    Agg,
    Arith,
    BoolOp,
    Cast,
    Compare,
    Lit,
    MathFn,
    Node,
    Regexp,
    StringFn,
    StringFnN,
    StringOp,
    Unary,
    When,
    between,
    is_in,
    is_predicate,
)
from komira._text_numbers import polars_cast

from . import _dt, _names, _types

__all__ = ["Expr", "ExprStringNameSpace", "col", "concat_str", "len", "lit", "when"]

_LITERALS = (
    bool,
    int,
    float,
    str,
    bytes,
    decimal.Decimal,
    datetime.date,
    datetime.datetime,
    datetime.time,
    datetime.timedelta,
)

# The dtype names a dtype argument takes (dataframe_surface_verbs.md, "dtypes"),
# each the Cast it builds: a primitive target, or an Arrow type alone.
_CAST_NUMERIC = frozenset(
    {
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
    }
)
_CAST_ARROW = frozenset({"string"})
# pyarrow's `str()` of a type, where it is not the dtype name.
_PYARROW_SPELLING = {"float": "float32", "double": "float64", "date32[day]": "date32"}

# The sum of each input type: (the type the argument is summed as, polars'
# type of the sum). The plan sums a signed integer or a boolean as INT64 and a
# float as FLOAT64; an Int32 or a Float32 is widened to INT64 or FLOAT64 first, as the engine has no
# arithmetic over Int32, and an unsigned integer too, since the engine's UINT64
# sum cannot be coalesced. polars' UInt32 (a boolean's or a
# UInt32's sum) is Int64 here (komira/pl/_types.py).
_SUMS = {
    "bool": (None, "int64"),
    "int8": (None, "int64"),
    "int16": (None, "int64"),
    "int32": ("int64", "int32"),
    "int64": (None, "int64"),
    "uint8": ("int64", "int64"),
    "uint16": ("int64", "int64"),
    "uint32": ("int64", "int64"),
    "float32": ("float64", "float32"),
    "float64": (None, "float64"),
}

_STATISTICS = {
    "mean": "mean",
    "median": "median",
    "std": "stddev_samp",
    "var": "var_samp",
}
# The engine aggregate of `std` and `var` for ddof=0, the population ones.
_POPULATION = {"std": "stddev_pop", "var": "var_pop"}


def _lower_value(value: object, scope) -> Node:
    """An `Expr`'s node, or a literal's."""
    if isinstance(value, Expr):
        return value._lower(scope)
    return Lit(_literal(value))


def _literal(value: object) -> object:
    if value is not None and not isinstance(value, _LITERALS):
        raise TypeError(
            f"a literal must be None, bool, int, float, str, bytes, a Decimal or a "
            f"date, time or timedelta, not {type(value).__name__}"
        )
    return value


def _as_expr(value: object) -> Expr:
    """`value` itself when it is an `Expr`, else `lit(value)`. A `str` is a
    literal, as polars reads it in an operator."""
    if isinstance(value, Expr):
        return value
    return lit(value)


def _dtype_name(dtype: object, verb: str) -> str:
    """The dtype name of a dtype argument: one of the names, or a
    `pyarrow.DataType` of one of those types (rules section 8, ruling 14)."""
    if isinstance(dtype, str):
        name = dtype
    elif type(dtype).__module__.split(".")[0] == "pyarrow":
        name = str(dtype)
        name = _PYARROW_SPELLING.get(name, name)
    else:
        raise TypeError(
            f"{verb}: a dtype is a pyarrow.DataType or a dtype name, not {type(dtype).__name__}"
        )
    if name not in _CAST_NUMERIC and name not in _CAST_ARROW:
        raise UnsupportedOperation(
            f"{verb}: the dtype {name!r} is not supported; use one of: "
            + ", ".join(sorted(_CAST_NUMERIC | _CAST_ARROW))
        )
    return name


def _cast(node: Node, name: str, try_cast: bool = False) -> Cast:
    if name in _CAST_NUMERIC:
        return Cast(node, name, try_cast)
    return Cast(node, None, try_cast, arrow=name)


def _sign_differs(r: Node, b: Node) -> Node | None:
    """The predicate that the remainder `r` of a division by `b` is not 0 and
    has the other sign from `b`, or None when it never holds (`b` the literal
    0, by which the remainder is null or NaN). A literal divisor's sign is
    read here; no two predicates are compared, which the engine does not do."""
    zero = Lit(0)
    if isinstance(b, Lit):
        if b.value is None:
            return None
        if b.value > 0:
            return Compare("lt", r, zero)
        if b.value < 0:
            return Compare("gt", r, zero)
        return None
    return BoolOp(
        "or",
        BoolOp("and", Compare("lt", r, zero), Compare("gt", b, zero)),
        BoolOp("and", Compare("gt", r, zero), Compare("lt", b, zero)),
    )


def _correction(r: Node, b: Node, then: Node, otherwise: Node) -> Node | None:
    """`then` where `r` and `b` differ in sign (`_sign_differs`), else
    `otherwise`; None when they never do."""
    differs = _sign_differs(r, b)
    if differs is None:
        return None
    return When(((differs, then),), otherwise)


class Expr:
    """A polars-shaped expression: a column, a literal, an operator over
    expressions, a function of one, or an aggregate. Built by `col`, `lit`,
    `when` and `len` and by the operators and methods of an `Expr`; lowered
    by the `LazyFrame` verb it is given to.

    An `Expr` has no truth value: `and`, `or`, `not` and `if` raise
    `TypeError`; write `&`, `|` and `~`.
    """

    __slots__ = ("_lower_fn", "_name", "_has_agg")

    def __init__(self, lower, name: str, has_agg: bool) -> None:
        object.__setattr__(self, "_lower_fn", lower)
        object.__setattr__(self, "_name", name)
        object.__setattr__(self, "_has_agg", has_agg)

    # ---- the attribute rule (rules section 5) --------------------------------

    def __getattr__(self, name: str):
        raise _names.missing("Expr", name)

    def __setattr__(self, name: str, value: object) -> None:
        if name.startswith("_"):
            object.__setattr__(self, name, value)
            return
        raise AttributeError(
            f"cannot set the attribute '{name}' of an Expr: an Expr is immutable; "
            "build a new one with its methods"
        )

    def __bool__(self) -> bool:
        raise TypeError(
            "the truth value of an Expr is ambiguous: combine predicates with & and | "
            "and negate one with ~, not with and, or and not"
        )

    def __repr__(self) -> str:
        return f"<komira.pl.Expr '{self._name}'>"

    # ---- building ----------------------------------------------------------------

    def _lower(self, scope) -> Node:
        return self._lower_fn(scope)

    def _unary(self, build) -> Expr:
        inner = self
        return Expr(lambda s: build(inner._lower(s), s), self._name, self._has_agg)

    def _binary(self, other: object, build, *, reflected: bool = False) -> Expr:
        right = _as_expr(other)
        left = self
        if reflected:
            left, right = right, left
        a, b = left, right
        return Expr(lambda s: build(a._lower(s), b._lower(s), s), a._name, a._has_agg or b._has_agg)

    def _no_agg(self, verb: str) -> None:
        if self._has_agg:
            raise UnsupportedOperation(
                f"{verb}: '{self._name}' is already an aggregate; an aggregate of an aggregate is not supported"
            )

    # ---- comparisons ----------------------------------------------------------------

    def __eq__(self, other: object) -> Expr:  # type: ignore[override]
        return self._binary(other, _compare("eq"))

    def __ne__(self, other: object) -> Expr:  # type: ignore[override]
        return self._binary(other, _compare("ne"))

    def __lt__(self, other: object) -> Expr:
        return self._binary(other, _compare("lt"))

    def __le__(self, other: object) -> Expr:
        return self._binary(other, _compare("le"))

    def __gt__(self, other: object) -> Expr:
        return self._binary(other, _compare("gt"))

    def __ge__(self, other: object) -> Expr:
        return self._binary(other, _compare("ge"))

    __hash__ = None  # type: ignore[assignment]

    # ---- boolean operators -------------------------------------------------------

    def __and__(self, other: object) -> Expr:
        return self._binary(
            other, lambda a, b, s: BoolOp("and", s.predicate(a, "&"), s.predicate(b, "&"))
        )

    def __rand__(self, other: object) -> Expr:
        return self._binary(
            other,
            lambda a, b, s: BoolOp("and", s.predicate(a, "&"), s.predicate(b, "&")),
            reflected=True,
        )

    def __or__(self, other: object) -> Expr:
        return self._binary(
            other, lambda a, b, s: BoolOp("or", s.predicate(a, "|"), s.predicate(b, "|"))
        )

    def __ror__(self, other: object) -> Expr:
        return self._binary(
            other,
            lambda a, b, s: BoolOp("or", s.predicate(a, "|"), s.predicate(b, "|")),
            reflected=True,
        )

    def __invert__(self) -> Expr:
        return self._unary(lambda a, s: Unary("not", s.predicate(a, "~")))

    def not_(self) -> Expr:
        """The negation of a boolean expression, as `~`."""
        return ~self

    # ---- arithmetic -------------------------------------------------------------------

    def __add__(self, other: object) -> Expr:
        return self._binary(other, _plain("add"))

    def __radd__(self, other: object) -> Expr:
        return self._binary(other, _plain("add"), reflected=True)

    def __sub__(self, other: object) -> Expr:
        return self._binary(other, _plain("sub"))

    def __rsub__(self, other: object) -> Expr:
        return self._binary(other, _plain("sub"), reflected=True)

    def __mul__(self, other: object) -> Expr:
        return self._binary(other, _plain("mul"))

    def __rmul__(self, other: object) -> Expr:
        return self._binary(other, _plain("mul"), reflected=True)

    def __truediv__(self, other: object) -> Expr:
        return self._binary(other, _true_div)

    def __rtruediv__(self, other: object) -> Expr:
        return self._binary(other, _true_div, reflected=True)

    def __floordiv__(self, other: object) -> Expr:
        return self._binary(other, _floor_div)

    def __rfloordiv__(self, other: object) -> Expr:
        return self._binary(other, _floor_div, reflected=True)

    def __mod__(self, other: object) -> Expr:
        return self._binary(other, _modulo)

    def __rmod__(self, other: object) -> Expr:
        return self._binary(other, _modulo, reflected=True)

    def __neg__(self) -> Expr:
        return self._unary(lambda a, s: Unary("negate", a))

    def __pos__(self) -> Expr:
        return self

    def abs(self) -> Expr:
        """The absolute value."""
        return self._unary(lambda a, s: Unary("abs", a))

    # ---- naming and types --------------------------------------------------------------

    def alias(self, name: str) -> Expr:
        """The same expression under the output name `name`."""
        if not isinstance(name, str):
            raise TypeError(f"alias: the name must be a str, not {type(name).__name__}")
        if name == "":
            raise ValueError("alias: the name must not be empty")
        return Expr(self._lower_fn, name, self._has_agg)

    def cast(self, dtype: object, *, strict: bool = True) -> Expr:
        """The value as `dtype` (a dtype name or a `pyarrow.DataType`). With
        `strict=False` a value that does not convert is null; with the default
        it fails the query. A float becomes an integer by truncation, as in
        polars, and text becomes a number only where polars reads one: ASCII
        digits with a sign, and for a float a `.`, an exponent, `inf` and `nan`
        (`komira/_text_numbers.py`); `' 12 '`, `'1_000'` and `'2.5'` as an
        integer do not convert. The casts supported are among int32, int64, float32, float64
        and string, and from a narrower integer to one of those numbers; any
        other is refused at the verb."""
        if not isinstance(strict, bool):
            raise TypeError(f"cast: strict must be a bool, not {type(strict).__name__}")
        name = _dtype_name(dtype, "cast")
        return self._unary(lambda a, s: _checked_cast(a, s, name, not strict))

    # ---- missing values ---------------------------------------------------------------

    def is_null(self) -> Expr:
        """Whether the value is null. A NaN is not null (rules section 8, ruling 6)."""
        return self._unary(lambda a, s: Unary("is_null", a))

    def is_not_null(self) -> Expr:
        """Whether the value is not null."""
        return self._unary(lambda a, s: Unary("is_not_null", a))

    def fill_null(self, value: object = None, strategy: object = None, limit: object = None) -> Expr:
        """The value, or `value` where it is null. `strategy="forward"` and
        `"backward"` fill from the nearest value before or after, as
        `forward_fill` and `backward_fill` do; `limit` and the other
        strategies are refused."""
        if value is not None and strategy is not None:
            raise ValueError("cannot specify both 'value' and 'strategy'.")
        if limit is not None:
            raise UnsupportedOperation("fill_null: limit= is not supported; every null is filled")
        if strategy is not None:
            from . import _fill as fills

            return fills.strategy(self, strategy)
        if value is None:
            raise TypeError("fill_null needs a value")
        fill = _as_expr(value)
        inner = self
        return Expr(
            lambda s: _fill(inner._lower(s), fill._lower(s), s),
            self._name,
            self._has_agg or fill._has_agg,
        )

    # ---- membership ---------------------------------------------------------------

    def is_in(self, other: object) -> Expr:
        """Whether the value equals one of the values of the list or tuple
        `other` (at most 64); a null value is never in it."""
        if not isinstance(other, (list, tuple)):
            raise UnsupportedOperation(
                f"is_in takes a list or tuple of values, not {type(other).__name__}"
            )
        values = tuple(_literal(v) for v in other)
        return self._unary(lambda a, s: is_in(_wide(a, _types.kind(a, s)), values))

    def is_between(self, lower_bound: object, upper_bound: object, closed: str = "both") -> Expr:
        """Whether the value lies between the bounds; `closed` (`both`, `left`,
        `right` or `none`) says which bounds count."""
        if closed not in ("both", "left", "right", "none"):
            raise ValueError(f"is_between: closed {closed!r} is not one of: both, left, right, none")
        lo, hi = _as_expr(lower_bound), _as_expr(upper_bound)
        inner = self
        return Expr(
            lambda s: _between(inner._lower(s), lo._lower(s), hi._lower(s), closed, s),
            self._name,
            self._has_agg or lo._has_agg or hi._has_agg,
        )

    # ---- aggregates ---------------------------------------------------------------

    def _aggregate(self, verb: str, build) -> Expr:
        """An aggregate of this expression: `build(arg, arg_type)` gives the
        `Agg` and the node polars' answer is over the aggregate's reference."""
        self._no_agg(verb)
        inner, name = self, self._name

        def lower(scope):
            row = scope.row()
            arg = inner._lower(row)
            agg, finish = build(arg, row.arrow_type(arg))
            return finish(scope.aggregate(agg, name))

        return Expr(lower, name, True)

    def sum(self) -> Expr:
        """The sum, 0 over no values, in polars' type for the input's (Int64
        where polars gives UInt32). The sum of a UInt64, a decimal or any other
        type is not supported yet."""

        def build(arg, found):
            if found not in _SUMS:
                raise UnsupportedOperation(
                    f"sum of a column of type {found} is not supported yet"
                )
            widen, final = _SUMS[found]
            work = "float64" if final.startswith("float") else "int64"

            def finish(ref):
                zero = Lit(0.0) if work == "float64" else Lit(0)
                total = When(((Unary("is_null", ref), zero),), ref)
                return _types.finish(total, work, final)

            if found == "bool":
                # The engine's SUM takes no boolean; polars' sum of one is the
                # number of trues, the sum of 1 for each true (a null adds 0).
                summed = When(((_is_true(arg), Lit(1)),), Lit(0))
            elif widen is None:
                summed = arg
            else:
                summed = Cast(arg, widen)
            return Agg("sum", (summed,)), finish

        return self._aggregate("sum", build)

    def min(self) -> Expr:
        """The smallest value; null over no values."""
        return self._aggregate("min", lambda arg, found: _pick("min", arg, found))

    def max(self) -> Expr:
        """The largest value; null over no values."""
        return self._aggregate("max", lambda arg, found: _pick("max", arg, found))

    def count(self) -> Expr:
        """The number of values that are not null, an Int64 (polars: UInt32)."""
        return self._aggregate("count", lambda arg, found: (Agg("count", (arg,)), _same))

    def n_unique(self) -> Expr:
        """The number of distinct values, an Int64 (polars: UInt32). A null
        counts as one value, as polars counts it."""
        self._no_agg("n_unique")
        inner, name = self, self._name

        def lower(scope):
            arg = inner._lower(scope.row())
            # The nulls are the rows less the values: count_if is not an
            # aggregate the engine's sinks serve, and these three are.
            distinct = scope.aggregate(Agg("count_distinct", (arg,)), name)
            rows = scope.aggregate(Agg("count"), name)
            values = scope.aggregate(Agg("count", (arg,)), name)
            extra = When(((Compare("gt", rows, values), Lit(1)),), Lit(0))
            return Arith("add", distinct, extra)

        return Expr(lower, name, True)

    def _statistic(self, verb: str, ddof: object = None) -> Expr:
        func = _STATISTICS[verb]
        if ddof is not None:
            if isinstance(ddof, bool) or ddof not in (0, 1):
                raise UnsupportedOperation(
                    f"{verb}: ddof={ddof!r} is not supported; use ddof=1, the sample {verb}, "
                    f"or ddof=0, the population {verb}"
                )
            if ddof == 0:
                func = _POPULATION[verb]

        def build(arg, found):
            finish = (lambda ref: Cast(ref, "float32")) if found == "float32" else _same
            return Agg(func, (_wide(arg, found),)), finish

        return self._aggregate(verb, build)

    def mean(self) -> Expr:
        """The mean; null over no values."""
        return self._statistic("mean")

    def median(self) -> Expr:
        """The median; null over no values."""
        return self._statistic("median")

    def std(self, ddof: int = 1) -> Expr:
        """The standard deviation: the sample one (`ddof=1`) or the population
        one (`ddof=0`); null over no values, and over one value for ddof=1."""
        return self._statistic("std", ddof)

    def var(self, ddof: int = 1) -> Expr:
        """The variance: the sample one (`ddof=1`) or the population one
        (`ddof=0`); null over no values, and over one value for ddof=1."""
        return self._statistic("var", ddof)

    def quantile(self, quantile: float, interpolation: str = "nearest") -> Expr:
        """The `quantile` quantile, as polars computes it; null over no
        values. `quantile` is a number from 0 to 1. Over the n values that
        are not null, sorted, the index is (n - 1) * quantile, and
        `interpolation` is polars' method: "nearest" (the default) takes the
        value at that index rounded half away from zero, "lower" the value at
        its floor, "higher" the value at its ceiling, "midpoint" the mean of
        those two, and "linear" interpolates between them (SQL's
        `quantile_cont`). Any other method is refused by name."""
        fraction = Lit(check_fraction(quantile, interpolation))
        # linear is SQL's quantile_cont, with no method argument.
        tail = (fraction,) if interpolation == "linear" else (fraction, Lit(interpolation))

        def build(arg, found):
            finish = (lambda ref: Cast(ref, "float32")) if found == "float32" else _same
            return Agg("quantile_cont", (_wide(arg, found), *tail)), finish

        return self._aggregate("quantile", build)

    # ---- windows (komira/pl/_window.py) ---------------------------------------------

    def over(
        self,
        partition_by=None,
        *more_exprs,
        order_by=None,
        descending: bool = False,
        nulls_last: bool = False,
        mapping_strategy: str = "group_to_rows",
    ) -> Expr:
        """This expression computed per partition of the columns
        `partition_by`: an aggregate is broadcast over its partition's rows.
        `order_by` (with `descending` and `nulls_last`) is the order the
        `cum_*` and `rolling_*` windows inside read rows in."""
        from . import _window

        return _window.over(self, partition_by, more_exprs, order_by, descending, nulls_last, mapping_strategy)

    def rank(self, method: str = "average", *, descending: bool = False, seed: object = None) -> Expr:
        """The rank of each value among the frame's (or, inside `over`, its
        partition's): `"average"`, `"min"`, `"max"` or `"dense"`. A null
        ranks null. An Int64 (polars: UInt32), a Float64 for `"average"`.
        `"ordinal"` breaks ties by the order of `over(order_by=...)` or the
        frame's sort, and is refused where there is none."""
        from . import _window

        return _window.rank(self, method, descending, seed)

    def cum_sum(self, *, reverse: bool = False) -> Expr:
        """The running sum in the frame's order (or `over(order_by=...)`),
        null where the value is null."""
        from . import _window

        return _window.cumulative(self, "sum", reverse)

    def cum_count(self, *, reverse: bool = False) -> Expr:
        """The running count of values that are not null, an Int64 (polars:
        UInt32)."""
        from . import _window

        return _window.cumulative(self, "count", reverse)

    def cum_min(self, *, reverse: bool = False) -> Expr:
        """The running minimum, null where the value is null."""
        from . import _window

        return _window.cumulative(self, "min", reverse)

    def cum_max(self, *, reverse: bool = False) -> Expr:
        """The running maximum, null where the value is null."""
        from . import _window

        return _window.cumulative(self, "max", reverse)

    def rolling_sum(self, window_size: int, weights=None, *, min_samples: int | None = None, center: bool = False) -> Expr:
        """The sum of the `window_size` rows up to this one, in the frame's
        order (or `over(order_by=...)`); null where fewer than `min_samples`
        of them (`window_size` when None) are not null."""
        from . import _window

        return _window.rolling(self, "sum", window_size, weights, min_samples, center)

    def rolling_mean(self, window_size: int, weights=None, *, min_samples: int | None = None, center: bool = False) -> Expr:
        """The mean of the `window_size` rows up to this one, as `rolling_sum`."""
        from . import _window

        return _window.rolling(self, "mean", window_size, weights, min_samples, center)

    def rolling_min(self, window_size: int, weights=None, *, min_samples: int | None = None, center: bool = False) -> Expr:
        """The minimum of the `window_size` rows up to this one, as `rolling_sum`."""
        from . import _window

        return _window.rolling(self, "min", window_size, weights, min_samples, center)

    def rolling_max(self, window_size: int, weights=None, *, min_samples: int | None = None, center: bool = False) -> Expr:
        """The maximum of the `window_size` rows up to this one, as `rolling_sum`."""
        from . import _window

        return _window.rolling(self, "max", window_size, weights, min_samples, center)

    def shift(self, n: int = 1, *, fill_value: object = None) -> Expr:
        """The value `n` rows before this one in the frame's order (or
        `over(order_by=...)`), `-n` rows after it when `n` is negative; null
        where there is no such row, as polars' API reference documents
        `Expr.shift`. It keeps the column's type; `fill_value` is refused."""
        from . import _window

        return _window.shift(self, n, fill_value)

    def diff(self, n: int = 1, null_behavior: str = "ignore") -> Expr:
        """The value less its `shift(n)`, in the column's type, as polars'
        API reference documents `Expr.diff`; null where there is no such
        row (`null_behavior="ignore"`).
        `null_behavior="drop"` changes the number of rows and is refused."""
        from . import _window

        return _window.diff(self, n, null_behavior)

    def forward_fill(self, limit: int | None = None) -> Expr:
        """Each null replaced by the nearest value before it in the frame's
        order (or `over(order_by=...)`); `limit` is refused."""
        from . import _fill as fills

        return fills.fill(self, "forward_fill", limit)

    def backward_fill(self, limit: int | None = None) -> Expr:
        """Each null replaced by the nearest value after it, as `forward_fill`."""
        from . import _fill as fills

        return fills.fill(self, "backward_fill", limit)

    def interpolate(self, method: str = "linear") -> Expr:
        """Each null between two values on the line between them by row
        position; nulls before the first and after the last stay null."""
        from . import _fill as fills

        return fills.interpolate(self, method)

    # ---- Python functions (komira/pl/_map.py) ----------------------------------

    def map_elements(
        self,
        function,
        return_dtype=None,
        *,
        skip_nulls: bool = True,
        pass_name: bool = False,
        strategy: str = "thread_local",
        returns_scalar: bool = False,
    ) -> Expr:
        """The column of the Python function `function` called on each value,
        which the engine runs in worker processes when the frame runs; a
        whole column of `with_columns` or `select`. `function` is a
        `komira.udf` or a plain function defined at the top level of a `.py`
        module (a lambda is refused), and `return_dtype` (a dtype name or a
        `pyarrow.DataType`) or its return hint gives the type. As in polars,
        `skip_nulls=True` gives a null for a null without a call and
        `skip_nulls=False` calls it with None. `strategy="threading"`,
        `pass_name=True` and `returns_scalar=True` are refused by name."""
        from . import _map

        return _map.map_elements(self, function, return_dtype, skip_nulls, pass_name, strategy, returns_scalar)

    def map_batches(
        self,
        function,
        return_dtype=None,
        *,
        agg_list: bool = False,
        is_elementwise: bool = False,
        returns_scalar: bool = False,
    ) -> Expr:
        """The column of the Python function `function` called on the
        column's values in batches, each a `pyarrow.Array` with its nulls,
        returning an array of the same length; the engine runs it in worker
        processes when the frame runs. polars gives the function the whole
        column unless `is_elementwise=True`, so only `is_elementwise=True` is
        taken. `function` and `return_dtype` are as in `map_elements`;
        `agg_list=True` and `returns_scalar=True` are refused by name."""
        from . import _map

        return _map.map_batches(self, function, return_dtype, agg_list, is_elementwise, returns_scalar)

    # ---- namespaces ------------------------------------------------------------

    @property
    def str(self) -> ExprStringNameSpace:
        """The string functions of this expression."""
        return ExprStringNameSpace(self)

    @property
    def dt(self):
        """The temporal functions of this expression (komira/pl/_dt.py)."""
        from ._dt import ExprDateTimeNameSpace

        return ExprDateTimeNameSpace(self)

    @property
    def struct(self):
        """The field access of a struct expression (komira/pl/_struct.py)."""
        from ._struct import ExprStructNameSpace

        return ExprStructNameSpace(self)


def _same(ref: Node) -> Node:
    return ref


def _is_true(node: Node) -> Node:
    """A boolean value as a predicate: itself when it is one, else compared
    with true."""
    return node if is_predicate(node) else Compare("eq", node, Lit(True))


def _pick(func: str, arg: Node, found: str):
    """`min` or `max`: over an Int32 or Float32 column the engine picks among
    Int64 or Float64 values, and the pick is cast back to the column's type;
    any other type is picked as it is."""
    if found in ("int32", "float32"):
        return Agg(func, (_wide(arg, found),)), lambda ref: Cast(ref, found)
    return Agg(func, (arg,)), _same


def _case(cases: tuple, default: Node, scope, verb: str) -> Node:
    """A `When` of `cases` ((predicate, value) pairs) and `default`, every
    value computed in the work type and the whole cast to polars' type
    (komira/pl/_types.py)."""
    values = [v for _, v in cases] + [default]
    kinds = [_types.kind(v, scope) for v in values]
    work, final = _types.case_types(kinds, verb)
    worked = [_types.to_work(v, k, work) for v, k in zip(values, kinds)]
    built = When(tuple((c, w) for (c, _), w in zip(cases, worked)), worked[-1])
    return _types.finish(built, work, final)


def _fill(value: Node, fill: Node, scope) -> Node:
    return _case(((Unary("is_null", value), fill),), value, scope, "fill_null")


def _plain(op: str):
    """`a <op> b` for `+`, `-` and `*`. The engine has no arithmetic over an
    Int32 or Float32 column, so such an operand is widened to Int64 or Float64;
    where polars' type is Int32 or Float32 (two such columns, or one beside a
    dynamic literal) the result is cast back once. `+` of two strings joins
    them, null where either is (komira/_text.py)."""

    def build(a: Node, b: Node, scope) -> Node:
        temporal = _dt.arith(op, a, b, scope)
        if temporal is not None:
            return temporal
        ka, kb = _types.kind(a, scope), _types.kind(b, scope)
        if op == "add" and (ka in _types.STRINGS or kb in _types.STRINGS):
            if not (ka in _types.STRINGS and kb in _types.STRINGS):
                other = kb if ka in _types.STRINGS else ka
                other = {_types.DYN_INT: "int literal", _types.DYN_FLOAT: "float literal"}.get(other, other)
                raise UnsupportedOperation(
                    f"+ of a string and a {other} is not supported: cast the other operand to a string first"
                )
            return _text.concat((a, b))
        numbers = _types.NUM4 | {_types.DYN_INT, _types.DYN_FLOAT}
        if ka in numbers and kb in numbers and ("int32" in (ka, kb) or "float32" in (ka, kb)):
            work, final = _types.case_types([ka, kb], op)
            if final in ("int32", "float32"):
                return _narrow_arith(op, a, ka, b, kb, final)
            return Arith(op, _wide(a, ka), _wide(b, kb))
        return Arith(op, a, b)

    return build


def _between(value: Node, lo: Node, hi: Node, closed: str, scope) -> Node:
    def wide(n):
        return _wide(n, _types.kind(n, scope))

    return between(wide(value), wide(lo), wide(hi), closed)


def _wide(node: Node, k: str) -> Node:
    """An Int32 or Float32 column as Int64 or Float64; any other node itself."""
    if k == "int32":
        return Cast(node, "int64")
    if k == "float32":
        return Cast(node, "float64")
    return node


def _ticks(node: Node, other: Node, scope) -> Node:
    """`node`, when it is a `datetime.timedelta` literal compared with a
    Duration column or expression `other`, as the integer of `other`'s
    ticks; any other node itself."""
    if isinstance(node, Lit) and isinstance(node.value, datetime.timedelta):
        found = scope.arrow_type(other)
        if found.startswith("duration_"):
            return Lit(duration_ticks(found, node.value, "column"))
    return node


def _compare(op: str):
    """A comparison; an Int32 or Float32 operand is compared as Int64 or
    Float64, which the engine compares (the answer is the same). A
    `datetime.timedelta` beside a Duration is the integer of the Duration's
    ticks."""

    def build(a: Node, b: Node, scope) -> Node:
        a, b = _ticks(a, b, scope), _ticks(b, a, scope)
        return Compare(op, _wide(a, _types.kind(a, scope)), _wide(b, _types.kind(b, scope)))

    return build


def _narrow_arith(op: str, a: Node, ka: str, b: Node, kb: str, final: str) -> Node:
    """`a <op> b` computed as Int64 (for an Int32 answer) or Float64 (for a
    Float32 one), then cast to `final`. Float32 `+ - * /` in Float64 then
    rounded once to Float32 is the Float32 answer itself."""
    if final == "int32":
        return Cast(Arith(op, _types.to_work(a, ka, "int64"), _types.to_work(b, kb, "int64")), final)
    return Cast(Arith(op, _as_float64(a, ka), _as_float64(b, kb)), final)


def _numbers(a: Node, b: Node, scope, verb: str) -> tuple[str, str, str]:
    """(kind of a, kind of b, polars' result type) of an arithmetic operator
    over two numbers; `UnsupportedOperation` for another type."""
    ka, kb = _types.kind(a, scope), _types.kind(b, scope)
    for k in (ka, kb):
        if k not in _types.NUM4 and k not in (_types.DYN_INT, _types.DYN_FLOAT):
            raise UnsupportedOperation(
                f"{verb} needs numbers (int32, int64, float32, float64), and an operand is of type {k}"
            )
    _, final = _types.case_types([ka, kb], verb)
    return ka, kb, final


def _true_div(a: Node, b: Node, scope) -> Node:
    """`a / b` as true division: both operands as Float64; when both are
    Float32 (or a Float32 and a literal), whose quotient polars gives as
    Float32, the Float64 quotient is cast to Float32."""
    ka, kb, final = _numbers(a, b, scope, "/")
    if final == "float32":
        return _narrow_arith("div", a, ka, b, kb, final)
    return Arith("div", _as_float64(a, ka), _as_float64(b, kb))


def _as_float64(node: Node, k: str) -> Node:
    if k == "float64" or k == _types.DYN_FLOAT:
        return node
    if k == _types.DYN_INT:
        return Lit(float(node.value))
    return Cast(node, "float64")


def _floor_div(a: Node, b: Node, scope) -> Node:
    """`a // b`, floored: over integers (computed as Int64) the plan's
    truncating quotient minus one where the remainder has the other sign from
    `b`; over floats the floor of the true quotient."""
    ka, kb, final = _numbers(a, b, scope, "//")
    if final.startswith("float"):
        return MathFn("floor", _true_div(a, b, scope))
    a64, b64 = _types.to_work(a, ka, "int64"), _types.to_work(b, kb, "int64")
    q = Arith("div", a64, b64)
    step = _correction(Arith("mod", a64, b64), b64, Lit(1), Lit(0))
    out = q if step is None else Arith("sub", q, step)
    return _types.finish(out, "int64", final)


def _modulo(a: Node, b: Node, scope) -> Node:
    """`a % b` with the sign of `b`: the plan's truncating remainder plus `b`
    where the remainder has the other sign from `b`, computed as Int64 or
    Float64."""
    ka, kb, final = _numbers(a, b, scope, "%")
    if final.startswith("float"):
        work = "float64"
        aw, bw = _as_float64(a, ka), _as_float64(b, kb)
    else:
        work = "int64"
        aw, bw = _types.to_work(a, ka, work), _types.to_work(b, kb, work)
    r = Arith("mod", aw, bw)
    zero = Lit(0.0) if work == "float64" else Lit(0)
    step = _correction(r, bw, bw, zero)
    out = r if step is None else Arith("add", r, step)
    return _types.finish(out, work, final)


def _checked_cast(node: Node, scope, target: str, try_cast: bool) -> Node:
    """`node` cast to `target`, when the engine runs that cast."""
    source = scope.arrow_type(node)
    numbers = _types.NUM4
    if source == target or (source in _types.STRINGS and target == "string"):
        return node
    if source in numbers and target in numbers:
        if source.startswith("float") and target.startswith("int"):
            return _cast(Unary("trunc", node), target, try_cast)
        return _cast(node, target, try_cast)
    if source in _types.SMALL_INTEGERS and target in numbers and not (
        source == "uint32" and target == "int32"
    ):
        return _cast(node, target, try_cast)
    if source in _types.STRINGS and target in numbers:
        return polars_cast(node, target, try_cast)
    if source in numbers and target == "string":
        return _cast(node, target, try_cast)
    raise UnsupportedOperation(f"cast: a cast from {source} to {target} is not supported yet")


class ExprStringNameSpace:
    """The string functions of an `Expr`, as `expr.str`."""

    __slots__ = ("_expr",)

    def __init__(self, expr: Expr) -> None:
        object.__setattr__(self, "_expr", expr)

    def __getattr__(self, name: str):
        raise _names.missing("ExprStringNameSpace", name)

    def __setattr__(self, name: str, value: object) -> None:
        if name.startswith("_"):
            object.__setattr__(self, name, value)
            return
        raise AttributeError(f"cannot set the attribute '{name}' of a string namespace")

    def to_lowercase(self) -> Expr:
        """The string in lower case."""
        return self._expr._unary(lambda a, s: StringFn("lower", a))

    def to_uppercase(self) -> Expr:
        """The string in upper case."""
        return self._expr._unary(lambda a, s: StringFn("upper", a))

    def len_chars(self) -> Expr:
        """The number of characters, an Int64 (polars: UInt32)."""
        return self._expr._unary(lambda a, s: StringFn("length", a))

    def starts_with(self, prefix: str) -> Expr:
        """Whether the string starts with the text `prefix`."""
        _need_text("str.starts_with", "prefix", prefix)
        return self._expr._unary(lambda a, s: StringOp("starts_with", a, prefix))

    def ends_with(self, suffix: str) -> Expr:
        """Whether the string ends with the text `suffix`."""
        _need_text("str.ends_with", "suffix", suffix)
        return self._expr._unary(lambda a, s: StringOp("ends_with", a, suffix))

    def contains(self, pattern: str, *, literal: bool = False, strict: bool = True) -> Expr:
        """Whether the string contains the text `pattern`. Only `literal=True`
        is supported: a regular expression is not yet."""
        _need_text("str.contains", "pattern", pattern)
        if literal is not True:
            raise UnsupportedOperation(
                "str.contains: a regular expression pattern is not supported yet; "
                "match the text itself with str.contains(pattern, literal=True)"
            )
        return self._expr._unary(lambda a, s: StringOp("contains", a, pattern))

    def to_date(self, format: str | None = None, *, strict: bool = True, exact: bool = True, cache: bool = True) -> Expr:
        """The text read as a Date by `format`, or by ISO 8601 when None
        (komira/pl/_dt.py). `cache` changes nothing."""
        return self._expr._unary(_dt.text_to("str.to_date", "date", format, None, None, strict, exact, "raise"))

    def to_datetime(
        self,
        format: str | None = None,
        *,
        time_unit: str | None = None,
        time_zone: str | None = None,
        strict: bool = True,
        exact: bool = True,
        cache: bool = True,
        ambiguous: str = "raise",
    ) -> Expr:
        """The text read as a Datetime of `time_unit` ("us" when None) by
        `format`, or by ISO 8601 when None. `cache` changes nothing."""
        unit = "us" if time_unit is None else time_unit
        return self._expr._unary(
            _dt.text_to("str.to_datetime", "datetime", format, unit, time_zone, strict, exact, ambiguous)
        )

    def strptime(
        self,
        dtype: object,
        format: str | None = None,
        *,
        strict: bool = True,
        exact: bool = True,
        cache: bool = True,
        ambiguous: str = "raise",
    ) -> Expr:
        """The text read as `dtype`, a pyarrow date32 or a timestamp of "ms",
        "us" or "ns", as `to_date` and `to_datetime` read it."""
        to, unit = _dt.strptime_target(dtype)
        return self._expr._unary(_dt.text_to("str.strptime", to, format, unit, None, strict, exact, ambiguous))

    def _strip(self, verb: str, characters: str | None, side: str) -> Expr:
        if characters is not None:
            _need_text(verb, "characters", characters)
        chars = _text.UNICODE_WHITE_SPACE if characters is None else characters
        return self._expr._unary(lambda a, s: _text.strip(a, chars, side))

    def strip_chars(self, characters: str | None = None) -> Expr:
        """The string without the characters of `characters` at either end,
        or without whitespace (Unicode's White_Space) there when None."""
        return self._strip("str.strip_chars", characters, "both")

    def strip_chars_start(self, characters: str | None = None) -> Expr:
        """The string without the characters of `characters` at its start,
        or without whitespace there when None."""
        return self._strip("str.strip_chars_start", characters, "left")

    def strip_chars_end(self, characters: str | None = None) -> Expr:
        """The string without the characters of `characters` at its end, or
        without whitespace there when None."""
        return self._strip("str.strip_chars_end", characters, "right")

    def split(self, by: str, *, inclusive: bool = False) -> Expr:
        """The pieces of the string cut at the text `by`, a list of strings."""
        _need_text("str.split", "by", by)
        if inclusive is not False:
            raise UnsupportedOperation(
                "str.split(inclusive=True) keeps each separator on the piece before it, which this release "
                "does not build: split with inclusive=False"
            )
        if by == "":
            raise UnsupportedOperation(
                "str.split: an empty by splits between characters, which this release does not build: "
                "give a separator with a character in it"
            )
        return self._expr._unary(lambda a, s: _text.split_list(a, by))

    def _replace(self, verb: str, pattern: str, value: str, literal: bool, every: bool) -> Expr:
        _need_text(verb, "pattern", pattern)
        _need_text(verb, "value", value)
        if not isinstance(literal, builtins.bool):
            raise TypeError(f"{verb}: literal must be a bool, not {type(literal).__name__}")
        if pattern == "" or (not literal and _text.matches_empty(pattern)):
            raise UnsupportedOperation(
                f"{verb}: the pattern {pattern!r} matches the empty string, so it matches between characters, "
                "which the engine counts in bytes and polars in characters: give a pattern that matches at least "
                "one character"
            )
        # polars reads a pattern with no ASCII punctuation, and its value, as text.
        literal = literal or _text.polars_reads_as_text(pattern)
        if literal and every:
            return self._expr._unary(lambda a, s: StringFnN("replace", (a, Lit(pattern), Lit(value))))
        if literal:
            regex, replacement = _text.literal_pattern(pattern), value.replace("\\", "\\\\")
        else:
            regex, replacement = pattern, _text.polars_replacement(value, pattern, verb)
        flags = "g" if every else ""
        return self._expr._unary(lambda a, s: Regexp("replace", a, regex, replacement=replacement, flags=flags))

    def replace(self, pattern: str, value: str, *, literal: bool = False, n: int = 1) -> Expr:
        """The string with the first match of `pattern` replaced by `value`.
        `pattern` is a regular expression in the engine's dialect (RE2's
        syntax without backreferences or lookaround, matched over bytes, the
        dialect pandas' `str.replace(regex=True)` takes), or the text itself
        with `literal=True`. In `value`, `$1` or `${1}` is group 1, `$0` the
        whole match and `$$` a `$`; with `literal=True` it is the text itself.
        As in polars, a pattern with no ASCII punctuation is read as the text
        itself, and so is its value: `replace("a", "$$")` writes `$$`."""
        verb = "str.replace"
        if isinstance(n, builtins.bool) or not isinstance(n, builtins.int):
            raise TypeError(f"{verb}: n must be an int, not {type(n).__name__}")
        if n != 1:
            raise UnsupportedOperation(
                f"{verb}(n={n}) replaces the first n matches, and the engine replaces the first or every one: "
                "use n=1, or str.replace_all for every match"
            )
        return self._replace(verb, pattern, value, literal, every=False)

    def replace_all(self, pattern: str, value: str, *, literal: bool = False) -> Expr:
        """The string with every match of `pattern` replaced by `value`, with
        the rules of `replace`."""
        return self._replace("str.replace_all", pattern, value, literal, every=True)


def _need_text(verb: str, what: str, value: object) -> None:
    if not isinstance(value, builtins.str):
        raise TypeError(f"{verb}: {what} must be a str, not {type(value).__name__}")


# polars' interpolation methods that komira serves, as the refusal names them.
QUANTILE_INTERPOLATIONS = ("nearest", "lower", "higher", "midpoint", "linear")


def check_fraction(quantile: object, interpolation: object) -> float:
    """`quantile`'s fraction once checked, as a float: a number from 0 to 1,
    with `interpolation` one of polars' methods komira serves."""
    if isinstance(quantile, Expr):
        raise UnsupportedOperation(
            "quantile: a fraction given as an expression is not supported; give a number from 0 to 1"
        )
    if isinstance(quantile, bool) or not isinstance(quantile, (int, float)):
        raise TypeError(f"quantile: the fraction must be a number from 0 to 1, not {type(quantile).__name__}")
    if not 0 <= quantile <= 1:
        raise ValueError(f"quantile should be between 0.0 and 1.0, not {quantile!r}")
    if not (isinstance(interpolation, builtins.str) and interpolation in QUANTILE_INTERPOLATIONS):
        raise UnsupportedOperation(
            f"quantile: interpolation={interpolation!r} is not supported; use 'nearest', 'lower', "
            f"'higher', 'midpoint' or 'linear'"
        )
    return float(quantile)


def concat_str(
    exprs: object, *more_exprs: object, separator: str = "", ignore_nulls: bool = False
) -> Expr:
    """The strings of `exprs` (an expression, a column name, or a list of
    them) and `more_exprs` joined by `separator`, row by row, named after the
    first: null where any is null, or with `ignore_nulls=True` joined from
    the ones that are not ('' where all are null). Every operand must be a
    string."""
    _need_text("concat_str", "separator", separator)
    if not isinstance(ignore_nulls, bool):
        raise TypeError(f"concat_str: ignore_nulls must be a bool, not {type(ignore_nulls).__name__}")
    listed = list(exprs) if isinstance(exprs, (list, tuple)) else [exprs]
    parts = [col(e) if isinstance(e, builtins.str) else _as_expr(e) for e in listed + list(more_exprs)]
    if not parts:
        raise ValueError("concat_str needs at least one expression")

    def lower(scope):
        nodes = []
        for e in parts:
            node = e._lower(scope)
            k = _types.kind(node, scope)
            if k not in _types.STRINGS:
                raise UnsupportedOperation(
                    f"concat_str: '{e._name}' is {k}, not a string: cast it to a string first"
                )
            nodes.append(node)
        if ignore_nulls:
            return _text.concat_ws(separator, tuple(nodes))
        joined = [nodes[0]]
        for node in nodes[1:]:
            if separator:
                joined.append(Lit(separator))
            joined.append(node)
        return _text.concat(tuple(joined))

    return Expr(lower, parts[0]._name, any(e._has_agg for e in parts))


def col(name: str) -> Expr:
    """The column `name` of the frame the expression is given to. One name: a
    list, a wildcard or a dtype selector is not supported yet."""
    if not isinstance(name, str):
        raise UnsupportedOperation(
            f"col() takes one column name, a str, not {type(name).__name__}; "
            "name each column with its own col()"
        )
    if name == "*" or (name.startswith("^") and name.endswith("$")):
        raise UnsupportedOperation(
            f"col({name!r}) selects columns by pattern, which is not supported yet; "
            "name each column with its own col()"
        )
    return Expr(lambda s: s.column(name), name, False)


def lit(value: object) -> Expr:
    """The constant `value`, named `literal`. An int is an Int32 where it is a
    column of its own, as in polars, and takes the type of a column beside it."""
    if isinstance(value, Expr):
        return value
    constant = Lit(_literal(value))
    return Expr(lambda s: constant, "literal", False)


def len() -> Expr:  # noqa: A001 - polars' own name
    """The number of rows, an Int64 (polars: UInt32), named `len`."""

    def lower(scope):
        return scope.aggregate(Agg("count"), "len")

    return Expr(lower, "len", True)


def when(condition: object) -> When_:
    """The first branch of `when(...).then(...).otherwise(...)`: the value of
    the first `then` whose condition holds, else the `otherwise` value."""
    return When_((), _as_condition(condition))


def _as_condition(condition: object) -> Expr:
    if not isinstance(condition, Expr):
        raise TypeError(f"when: the condition must be an Expr, not {type(condition).__name__}")
    return condition


class When_:
    """`when(condition)` before its `then`."""

    __slots__ = ("_cases", "_condition")

    def __init__(self, cases: tuple, condition: Expr) -> None:
        object.__setattr__(self, "_cases", cases)
        object.__setattr__(self, "_condition", condition)

    def __getattr__(self, name: str):
        raise _names.missing("When", name)

    def then(self, value: object) -> Then:
        """The value where the condition holds."""
        return Then(self._cases + ((self._condition, _as_expr(value)),))


class Then:
    """`when(...).then(...)`: needs `otherwise`, or another `when`."""

    __slots__ = ("_cases",)

    def __init__(self, cases: tuple) -> None:
        object.__setattr__(self, "_cases", cases)

    def __getattr__(self, name: str):
        if not name.startswith("_") and hasattr(Expr, name):
            raise AttributeError(
                f"when(...).then(...) needs .otherwise(value) before .{name}(): "
                "say what the rows no condition holds for are"
            )
        raise _names.missing("Then", name)

    def when(self, condition: object) -> When_:
        """The next branch, tried when no earlier condition holds."""
        return When_(self._cases, _as_condition(condition))

    def otherwise(self, value: object) -> Expr:
        """The value where no condition holds: the finished expression, named
        after the first `then` value. The values are numbers or strings, in
        polars' common type of them; boolean values are not supported yet."""
        cases = self._cases
        default = _as_expr(value)
        has_agg = default._has_agg or any(c._has_agg or v._has_agg for c, v in cases)

        def lower(scope):
            built = tuple(
                (scope.predicate(c._lower(scope), "when"), v._lower(scope)) for c, v in cases
            )
            return _case(built, default._lower(scope), scope, "when")

        return Expr(lower, cases[0][1]._name, has_agg)
