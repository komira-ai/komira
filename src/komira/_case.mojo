"""The plan of `when(...).then(...).otherwise(...)`, as komira's Python frames
build it (python/komira/pl/_expr.py, `_case`), with its refusals.

A `when` is a CASE: each condition in order, then its value, and the
`otherwise` value. A condition that is a Boolean column or value, not a
comparison or a test, is compared with true, as Python's frames do; a NULL
condition is not true. The values are typed as fill_null's are
(`_types.case_types`): every value is computed in the work type, Int64,
Float64 or String, and the CASE cast once to polars' type when that is Int32
or Float32. An Int or Float64 literal takes the type of the values beside it,
and a NULL value (`then(None)`) any type: in a Float64 CASE it is a Float64
NULL, in a String one a NULL cast to a String, and an Int64 NULL otherwise.
The CASE is typed by its first value, nullable. An alias inside a value
changes nothing, as in Python, where an alias only names an output.

Refused by name (EXPRESSION_UNSUPPORTED, at stage BIND), with Python's
message: a condition that is not a Boolean, a Boolean or another value that is
not a number or a string, strings beside numbers, and every value NULL.
"""

from komira_error import KomiraError
from plan_proto.plan import WireExpr, WireField, WireWhen, WireWhenCase
from plan_proto.plan_vocabulary import BinaryOp, DTypeCode, ScalarKind

from ._plan import Typed, _binary, _expr, _kind, _literal, _scalar, _to_work, cast_to, field, scalar
from ._types import ARROW_BOOL, ARROW_FLOAT64, ARROW_STRING, DYN_NULL, arrow_name, case_types, unsupported
from .expr import (
    Expr,
    _ALIAS,
    _BINARY,
    _BOOL,
    _IS_NOT_NULL,
    _IS_NULL,
    _NOT,
    _NULL,
    _STR_OP,
)


def bare(e: Expr) -> Expr:
    """`e` without the aliases around it."""
    if e._kind == _ALIAS:
        return bare(e._args[0])
    return e.copy()


def is_predicate(e: Expr) -> Bool:
    """Whether `e` is a comparison, `&`, `|`, `~`, a NULL test, a string test
    or a Boolean literal: a value Python's frames take as a condition as it
    is."""
    var b = bare(e)
    if b._kind == _BINARY:
        return b._op >= BinaryOp.BIN_EQ
    return (
        b._kind == _NOT
        or b._kind == _IS_NULL
        or b._kind == _IS_NOT_NULL
        or b._kind == _STR_OP
        or b._kind == _BOOL
    )


def _condition(e: Expr, fields: List[WireField]) raises KomiraError -> WireExpr:
    var t = scalar(e, fields)
    if is_predicate(e):
        return t.expr.copy()
    if t.field.arrow_type_id != ARROW_BOOL:
        raise unsupported("when needs a boolean expression, and this one is of type " + arrow_name(t.field.arrow_type_id))
    var true = _literal(_scalar(ScalarKind.SCALAR_KIND_DTYPE, DTypeCode._DT_BOOL, 0, 0, "", True))
    return _binary(BinaryOp.BIN_EQ, t.expr.copy(), true^)


def _null(work: UInt32) -> WireExpr:
    """A NULL of the work type `work`: a Float64 NULL, an Int64 NULL cast to
    a String, or an Int64 NULL, as Python's encoder writes it."""
    var s = _scalar(ScalarKind.SCALAR_KIND_DTYPE, 0, 0, 0, "", False)
    s.null_dtype_code = DTypeCode(DTypeCode._DT_FLOAT64 if work == ARROW_FLOAT64 else DTypeCode._DT_INT64)
    var null = _literal(s^)
    if work == ARROW_STRING:
        return cast_to(null^, ARROW_STRING)
    return null^


def _one(var e: WireExpr) -> List[WireExpr]:
    var out = List[WireExpr]()
    out.append(e^)
    return out^


def when_typed(e: Expr, fields: List[WireField]) raises KomiraError -> Typed:
    """The `when` expression `e` (its conditions and values in turn, then the
    `otherwise` value) over the columns `fields`."""
    var count = len(e._args) // 2
    var conditions = List[WireExpr]()
    var values = List[Expr]()
    var typed = List[Optional[Typed]]()
    var kinds = List[UInt32]()
    for i in range(count + 1):
        if i < count:
            conditions.append(_condition(e._args[2 * i], fields))
        var at = 2 * i + 1 if i < count else 2 * count
        var v = bare(e._args[at])
        if v._kind == _NULL:
            typed.append(None)
            kinds.append(DYN_NULL)
        else:
            var t = scalar(v, fields)
            kinds.append(_kind(v, t))
            typed.append(t^)
        values.append(v^)
    var types = case_types(kinds, "when")
    var work = types[0]
    var final = types[1]
    var worked = List[WireExpr]()
    for i in range(count + 1):
        if typed[i]:
            worked.append(_to_work(values[i], typed[i].value(), kinds[i], work))
        else:
            worked.append(_null(work))
    var cases = List[WireWhenCase]()
    for i in range(count):
        cases.append(WireWhenCase(_one(conditions[i].copy()), _one(worked[i].copy())))
    var built = _expr(10)
    built.when.append(WireWhen(cases^, _one(worked[count].copy())))
    if work == ARROW_STRING:
        # A string CASE is typed by its first value: a NULL is cast to a
        # String, any other value keeps its string type.
        var first = typed[0].value().field.arrow_type_id if typed[0] else ARROW_STRING
        return Typed(built^, field("case", first, 0, True))
    if work == final:
        return Typed(built^, field("case", work, Int(work), True))
    return Typed(cast_to(built^, final), field("case", final, Int(final), True))
