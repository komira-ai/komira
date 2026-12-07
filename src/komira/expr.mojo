"""`Expr`: a column expression of a LazyFrame, polars-shaped.

`col("x")` names a column and `lit(1)` is a literal. An Expr compares with
`==`, `!=`, `<`, `<=`, `>`, `>=` (an Int, Float64 or String beside it is a
literal, and a Bool too for `==` and `!=`), combines with `&`, `|` and `~`,
computes with `+`, `-` and `*` (an Int or Float64 on either side is a
literal), renames with `alias`, and aggregates with `sum`, `mean`, `min`, `max`
(over Int64 and Float64) and `count`; the package's `len()` counts rows.
`is_null`, `is_not_null`, `fill_null` and `cast` handle NULLs and types as
komira's Python frames do. An Expr is a value that does no I/O: its column
names and types are checked when the frame it is part of is collected.

Its output name follows polars: a column keeps its name, an expression takes
the name of its leftmost input (a literal's is `literal`), an aggregate takes
its input's, `len()` is `len`, and `alias` sets it.
"""

from plan_proto.plan_vocabulary import AggFn, BinaryOp

comptime _COL = 0
comptime _INT = 1
comptime _FLOAT = 2
comptime _STRING = 3
comptime _BOOL = 4
comptime _BINARY = 5
comptime _NOT = 6
comptime _ALIAS = 7
comptime _AGG = 8
comptime _LEN = 9
comptime _IS_NULL = 10
comptime _IS_NOT_NULL = 11
comptime _FILL = 12
comptime _CAST = 13


struct Expr(Copyable, Movable):
    """A column expression: a column, a literal, an operator over expressions,
    an alias or an aggregate. Build one with `col`, `lit` or the package's
    `len`."""

    var _kind: Int
    var _op: Int
    var _text: String
    var _int: Int64
    var _float: Float64
    var _bool: Bool
    var _args: List[Expr]

    def __init__(out self, *, _kind: Int, _op: Int = 0, _text: String = "", _int: Int64 = 0, _float: Float64 = 0, _bool: Bool = False):
        self._kind = _kind
        self._op = _op
        self._text = _text
        self._int = _int
        self._float = _float
        self._bool = _bool
        self._args = List[Expr]()

    def __init__(out self, *, copy: Self):
        self._kind = copy._kind
        self._op = copy._op
        self._text = copy._text.copy()
        self._int = copy._int
        self._float = copy._float
        self._bool = copy._bool
        self._args = copy._args.copy()

    def __deinit__(deinit self):
        pass

    def _with(self, kind: Int, op: Int, var other: Expr) -> Expr:
        var out = Expr(_kind=kind, _op=op)
        out._args.append(self.copy())
        out._args.append(other^)
        return out^

    # Comparisons: a bool, true where both sides compare so.
    def __eq__(self, other: Expr) -> Expr:
        return self._with(_BINARY, BinaryOp.BIN_EQ, other.copy())

    def __eq__(self, other: Int) -> Expr:
        return self == lit(other)

    def __eq__(self, other: Float64) -> Expr:
        return self == lit(other)

    def __eq__(self, other: String) -> Expr:
        return self == lit(other)

    def __eq__(self, other: Bool) -> Expr:
        return self == lit(other)

    def __ne__(self, other: Expr) -> Expr:
        return self._with(_BINARY, BinaryOp.BIN_NE, other.copy())

    def __ne__(self, other: Int) -> Expr:
        return self != lit(other)

    def __ne__(self, other: Float64) -> Expr:
        return self != lit(other)

    def __ne__(self, other: String) -> Expr:
        return self != lit(other)

    def __ne__(self, other: Bool) -> Expr:
        return self != lit(other)

    def __lt__(self, other: Expr) -> Expr:
        return self._with(_BINARY, BinaryOp.BIN_LT, other.copy())

    def __lt__(self, other: Int) -> Expr:
        return self < lit(other)

    def __lt__(self, other: Float64) -> Expr:
        return self < lit(other)

    def __lt__(self, other: String) -> Expr:
        return self < lit(other)

    def __le__(self, other: Expr) -> Expr:
        return self._with(_BINARY, BinaryOp.BIN_LE, other.copy())

    def __le__(self, other: Int) -> Expr:
        return self <= lit(other)

    def __le__(self, other: Float64) -> Expr:
        return self <= lit(other)

    def __le__(self, other: String) -> Expr:
        return self <= lit(other)

    def __gt__(self, other: Expr) -> Expr:
        return self._with(_BINARY, BinaryOp.BIN_GT, other.copy())

    def __gt__(self, other: Int) -> Expr:
        return self > lit(other)

    def __gt__(self, other: Float64) -> Expr:
        return self > lit(other)

    def __gt__(self, other: String) -> Expr:
        return self > lit(other)

    def __ge__(self, other: Expr) -> Expr:
        return self._with(_BINARY, BinaryOp.BIN_GE, other.copy())

    def __ge__(self, other: Int) -> Expr:
        return self >= lit(other)

    def __ge__(self, other: Float64) -> Expr:
        return self >= lit(other)

    def __ge__(self, other: String) -> Expr:
        return self >= lit(other)

    # Boolean operators, over bool expressions.
    def __and__(self, other: Expr) -> Expr:
        return self._with(_BINARY, BinaryOp.BIN_AND, other.copy())

    def __or__(self, other: Expr) -> Expr:
        return self._with(_BINARY, BinaryOp.BIN_OR, other.copy())

    def __invert__(self) -> Expr:
        var out = Expr(_kind=_NOT)
        out._args.append(self.copy())
        return out^

    # Arithmetic, over int64 and float64 expressions.
    def __add__(self, other: Expr) -> Expr:
        return self._with(_BINARY, BinaryOp.BIN_ADD, other.copy())

    def __add__(self, other: Int) -> Expr:
        return self + lit(other)

    def __add__(self, other: Float64) -> Expr:
        return self + lit(other)

    def __radd__(self, other: Int) -> Expr:
        return lit(other) + self

    def __radd__(self, other: Float64) -> Expr:
        return lit(other) + self

    def __sub__(self, other: Expr) -> Expr:
        return self._with(_BINARY, BinaryOp.BIN_SUB, other.copy())

    def __sub__(self, other: Int) -> Expr:
        return self - lit(other)

    def __sub__(self, other: Float64) -> Expr:
        return self - lit(other)

    def __rsub__(self, other: Int) -> Expr:
        return lit(other) - self

    def __rsub__(self, other: Float64) -> Expr:
        return lit(other) - self

    def __mul__(self, other: Expr) -> Expr:
        return self._with(_BINARY, BinaryOp.BIN_MUL, other.copy())

    def __mul__(self, other: Int) -> Expr:
        return self * lit(other)

    def __mul__(self, other: Float64) -> Expr:
        return self * lit(other)

    def __rmul__(self, other: Int) -> Expr:
        return lit(other) * self

    def __rmul__(self, other: Float64) -> Expr:
        return lit(other) * self

    def alias(self, name: String) -> Expr:
        """This expression, with the output name `name`."""
        var out = Expr(_kind=_ALIAS, _text=name)
        out._args.append(self.copy())
        return out^

    def _agg(self, op: Int) -> Expr:
        var out = Expr(_kind=_AGG, _op=op)
        out._args.append(self.copy())
        return out^

    def sum(self) -> Expr:
        """The sum of the values, 0 when there are none (polars' sum)."""
        return self._agg(AggFn.AGG_SUM)

    def mean(self) -> Expr:
        """The mean of the values, a float64; NULL when there are none."""
        return self._agg(AggFn.AGG_MEAN)

    def min(self) -> Expr:
        """The least value, over Int64 and Float64; NULL when there are
        none."""
        return self._agg(AggFn.AGG_MIN)

    def max(self) -> Expr:
        """The greatest value, over Int64 and Float64; NULL when there are
        none."""
        return self._agg(AggFn.AGG_MAX)

    def count(self) -> Expr:
        """The number of values that are not NULL, an int64."""
        return self._agg(AggFn.AGG_COUNT)

    def _of(self, kind: Int) -> Expr:
        var out = Expr(_kind=kind)
        out._args.append(self.copy())
        return out^

    def is_null(self) -> Expr:
        """Whether the value is NULL, a Boolean that is never NULL. A NaN is
        not NULL."""
        return self._of(_IS_NULL)

    def is_not_null(self) -> Expr:
        """Whether the value is not NULL."""
        return self._of(_IS_NOT_NULL)

    def fill_null(self, value: Optional[Expr] = None, *, strategy: Optional[String] = None, limit: Optional[Int] = None) -> Expr:
        """The value, or `value` where it is NULL. Over numbers the answer is
        polars' common type of the two (an Int or Float64 literal takes the
        column's type, as in polars); over strings it is a string; mixing
        the two, or any other type, is refused when the frame is collected
        (EXPRESSION_UNSUPPORTED). A `strategy` or a `limit`, which fill from
        neighbouring rows, are refused too: a frame has no row order to fill
        by. No `value` is refused (ARGUMENT_INVALID)."""
        var out = self._of(_FILL)
        if value:
            out._args.append(value.value().copy())
        # A fill from neighbouring rows, refused when the frame is collected.
        if strategy:
            out._bool = True
        if limit:
            out._bool = True
        return out^

    def fill_null(self, value: Int) -> Expr:
        """The value, or the literal `value` where it is NULL."""
        return self.fill_null(lit(value))

    def fill_null(self, value: Float64) -> Expr:
        """The value, or the literal `value` where it is NULL."""
        return self.fill_null(lit(value))

    def fill_null(self, value: String) -> Expr:
        """The value, or the literal `value` where it is NULL."""
        return self.fill_null(lit(value))

    def cast(self, dtype: String, *, strict: Bool = True) -> Expr:
        """The value as the type named `dtype`: "int32", "int64", "float32",
        "float64" or "string" (or the value's own type, "bool" included).
        With `strict=False` a value that does not convert is NULL; with the
        default it fails the query. A float becomes an integer by truncation,
        as in polars. Another name, or a cast the engine does not run, is
        refused when the frame is collected (EXPRESSION_UNSUPPORTED)."""
        var out = self._of(_CAST)
        out._text = dtype
        out._bool = strict
        return out^


def col(name: String) -> Expr:
    """The column `name` of the frame."""
    return Expr(_kind=_COL, _text=name)


def lit(value: Int) -> Expr:
    """An int64 literal."""
    return Expr(_kind=_INT, _int=Int64(value))


def lit(value: Float64) -> Expr:
    """A float64 literal."""
    return Expr(_kind=_FLOAT, _float=value)


def lit(value: String) -> Expr:
    """A string literal."""
    return Expr(_kind=_STRING, _text=value)


def lit(value: Bool) -> Expr:
    """A bool literal."""
    return Expr(_kind=_BOOL, _bool=value)


def _len() -> Expr:
    """The number of rows, an int64 named `len`. The package exports it as
    `len`, polars' name; this module keeps the builtin `len`."""
    return Expr(_kind=_LEN)
