"""The statistics of a LazyFrame's aggregates: `median()`, `std(ddof)`,
`var(ddof)` and `quantile(q, interpolation)`, as komira's Python frames
build them (python/komira/pl/_expr.py).

Each is a nullable float64 aggregate over Int64 and Float64: `median` is
MEDIAN, `std` STDDEV_SAMP (ddof=1, the default) or STDDEV_POP (ddof=0), `var`
VAR_SAMP or VAR_POP, and `quantile` QUANTILE_CONT, its fraction the
aggregate's second slot and, for each of polars' methods but "linear"
("nearest", polars' default, "lower", "higher" and "midpoint"), the method's
name its third slot, a string literal (`_plan`). "linear" has no third slot:
it is SQL's quantile_cont.

Refused by name, with the message Python's komira.pl gives: a `ddof` that is
neither 0 nor 1 and an interpolation that is none of polars' five methods
(EXPRESSION_UNSUPPORTED); a fraction outside 0 to 1
(ARGUMENT_INVALID); and a statistic over rows, inside `over` or beside a
column, which no window function of the engine computes
(EXPRESSION_UNSUPPORTED).
"""

from komira_error import KomiraError
from plan_proto.plan import WireExpr
from plan_proto.plan_vocabulary import AggFn, DTypeCode, ScalarKind

from ._plan import _agg_name, _literal, _scalar, describe, output_name
from ._types import invalid, unsupported
from .expr import Expr


def is_statistic(op: Int) -> Bool:
    """Whether `op` is a nullable float64 aggregate: `mean` or a statistic."""
    return op == AggFn.AGG_MEAN or has_no_window(op)


def has_no_window(op: Int) -> Bool:
    """Whether `op` is a statistic no window function of the engine computes."""
    return (
        op == AggFn.AGG_MEDIAN
        or op == AggFn.AGG_QUANTILE_CONT
        or op == AggFn.AGG_STDDEV_SAMP
        or op == AggFn.AGG_STDDEV_POP
        or op == AggFn.AGG_VAR_SAMP
        or op == AggFn.AGG_VAR_POP
    )


def statistic_name(op: Int) -> String:
    """The verb that builds the statistic `op`, one `has_no_window` holds:
    `median`, `quantile`, `std` or `var`."""
    if op == AggFn.AGG_MEDIAN:
        return "median"
    if op == AggFn.AGG_QUANTILE_CONT:
        return "quantile"
    if op == AggFn.AGG_STDDEV_SAMP or op == AggFn.AGG_STDDEV_POP:
        return "std"
    return "var"


def quantile_fraction(e: Expr) -> List[WireExpr]:
    """The aggregate's second slot: for `quantile`, its fraction as a float64
    literal; for every other aggregate, nothing."""
    var fraction = List[WireExpr]()
    if e._op == AggFn.AGG_QUANTILE_CONT:
        fraction.append(_literal(_scalar(ScalarKind.SCALAR_KIND_DTYPE, DTypeCode._DT_FLOAT64, 0, e._float, "", False)))
    return fraction^


def quantile_method(e: Expr) -> List[WireExpr]:
    """The aggregate's third slot: for `quantile` by a method other than
    "linear", the method's name as a string literal; for "linear" and every
    other aggregate, nothing."""
    var method = List[WireExpr]()
    if e._op == AggFn.AGG_QUANTILE_CONT and e._text != "linear":
        method.append(_literal(_scalar(ScalarKind.SCALAR_KIND_STRING, 0, 0, 0, e._text, False)))
    return method^


def _is_interpolation(how: String) -> Bool:
    """Whether `how` is one of polars' methods the engine computes."""
    return how == "nearest" or how == "lower" or how == "higher" or how == "midpoint" or how == "linear"


def check_statistic(e: Expr) raises KomiraError:
    """The arguments of `std`, `var` and `quantile`, refused as the library
    would not serve them."""
    var op = e._op
    if op == AggFn.AGG_QUANTILE_CONT:
        if not (e._float >= 0.0 and e._float <= 1.0):
            raise invalid(describe(e) + ": the quantile is a number from 0 to 1, not " + String(e._float))
        if not _is_interpolation(e._text):
            raise unsupported(
                describe(e) + ": interpolation=\"" + e._text + "\" is not supported; use \"nearest\", \"lower\", \"higher\", \"midpoint\" or \"linear\""
            )
    elif _agg_name(op) == "std" or _agg_name(op) == "var":
        if e._int != 0 and e._int != 1:
            raise unsupported(
                describe(e) + ": ddof=" + String(e._int) + " is not supported; use ddof=1, the sample " + _agg_name(op) + ", or ddof=0, the population " + _agg_name(op)
            )


def refuse_window(e: Expr, verb: String) raises KomiraError:
    """The statistic `e` as a window (inside `over` or beside a column of a
    row-wise verb), refused as Python's komira.pl refuses it."""
    if has_no_window(e._op):
        raise unsupported(
            verb + ": " + _agg_name(e._op) + "() of \"" + output_name(e) + "\" over rows (a window) is not supported: the plan has no window function for it; aggregate it in group_by().agg(...) and join the result"
        )
