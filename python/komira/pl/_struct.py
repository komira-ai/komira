"""`expr.struct`, the field access of a struct `Expr`, and the fields that
`LazyFrame.unnest` expands a struct column into.

`field(name)` is one field of each struct value, a plan `StructField` over the
expression, named by the field as polars names it; a null struct gives a null.
The expression must be a struct and the struct must have the field: each is
refused at the verb that lowers it, naming the type or listing the fields.
"""

from __future__ import annotations

from komira._ops import StructField

from . import _names

__all__ = ["ExprStructNameSpace", "struct_field", "struct_fields"]


def struct_fields(verb: str, wire_field) -> list[str]:
    """The field names of the struct column `wire_field`, or the refusal
    naming its type."""
    from komira._plan._wire import arrow_name

    found = arrow_name(wire_field.arrow_type_id)
    if found != "struct":
        raise TypeError(f"{verb} needs a struct column, and '{wire_field.name}' is of type {found}")
    return list(wire_field.child_names)


def struct_field(verb: str, node, scope, name: str):
    """`StructField(node, name)`, once `node` is known to be a struct with the
    field `name`."""
    found = scope.arrow_type(node)
    if found != "struct":
        raise TypeError(f"{verb} needs a struct expression, and this one is of type {found}")
    out = StructField(node, name)
    scope.arrow_type(out)  # a field the struct does not have raises KeyError, listing them
    return out


class ExprStructNameSpace:
    """The field access of an `Expr`, as `expr.struct`."""

    __slots__ = ("_expr",)

    def __init__(self, expr) -> None:
        object.__setattr__(self, "_expr", expr)

    def __getattr__(self, name: str):
        raise _names.missing("ExprStructNameSpace", name)

    def __setattr__(self, name: str, value: object) -> None:
        raise AttributeError(f"cannot set the attribute '{name}' of a struct namespace")

    def field(self, name: str) -> object:
        """The field `name` of each struct value, named `name`."""
        from ._expr import Expr

        if not isinstance(name, str):
            raise TypeError(f"struct.field: the name must be a str, not {type(name).__name__}")
        inner = self._expr
        return Expr(
            lambda s: struct_field("struct.field", inner._lower(s), s, name), name, inner._has_agg
        )
