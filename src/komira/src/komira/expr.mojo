"""`Expr`: a column expression of a LazyFrame, polars-shaped.

`col("x")` names a column and `lit(1)` is a literal. An Expr compares with
`==`, `!=`, `<`, `<=`, `>`, `>=` (an Int, Float64 or String beside it is a
literal, and a Bool too for `==` and `!=`), combines with `&`, `|` and `~`,
computes with `+`, `-`, `*`, `//` and `%` (an Int or Float64 on either side
is a literal; `//` and `%` floor as Python's do; `+` of two String
expressions, or of one and a String, joins them, NULL where either is), tests
a range with `is_between`, renames with `alias`, and aggregates with `sum`,
`mean`, `median`, `quantile`, `std`, `var`, `min`, `max` (over Int64 and
Float64) and `count`; the package's `len()` counts rows.
`is_null`, `is_not_null`, `fill_null` and `cast` handle NULLs and types as
komira's Python frames do, and so do the string functions under `.str` and
the temporal ones under `.dt`. `-` of two Dates or of two Datetimes of one
unit is a Duration, and `from_epoch` reads an integer as a Datetime or a
Date. `when(...).then(...).otherwise(...)` picks a
value by conditions, `over(...)` computes an aggregate or a `rank` per
partition of columns, and an aggregate beside the rows of a `select`,
`with_columns` or `filter` is broadcast over them, as in komira's Python
frames. An Expr is a value that does no I/O: its column names and types are
checked when the frame it is part of is collected.

Its output name follows polars: a column keeps its name, an expression takes
the name of its leftmost input (a literal's is `literal`), an aggregate takes
its input's, `len()` is `len`, a `when` takes its first `then` value's, and
`alias` sets it.
"""

from plan_proto.plan_vocabulary import AggFn, BinaryOp, StringFn, StringOp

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
comptime _STR_FN = 14
comptime _STR_OP = 15
comptime _TRUNCATE = 16
comptime _NULL = 17
comptime _WHEN = 18
comptime _OVER = 19
comptime _RANK = 20
# A column a verb computes for a window (komira._window): `_text` names it,
# `_args[0]` is the expression it stands for, and `_args[1]`, when there, the
# expression over window columns that gives its value.
comptime _SLOT = 21
comptime _STRIP = 22
comptime _FLOORDIV = 23
comptime _MODULO = 24
comptime _BETWEEN = 25
comptime _EPOCH = 26
comptime _TOTAL = 27
comptime _FROM_EPOCH = 28
comptime _PARSE = 29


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

    def __add__(self, other: String) -> Expr:
        return self + lit(other)

    def __radd__(self, other: Int) -> Expr:
        return lit(other) + self

    def __radd__(self, other: Float64) -> Expr:
        return lit(other) + self

    def __radd__(self, other: String) -> Expr:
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

    def __floordiv__(self, other: Expr) -> Expr:
        """`self // other`, floored as Python's: an Int64 over two integers,
        NULL where the divisor is 0; a Float64 when either side is one."""
        return self._with(_FLOORDIV, 0, other.copy())

    def __floordiv__(self, other: Int) -> Expr:
        return self // lit(other)

    def __floordiv__(self, other: Float64) -> Expr:
        return self // lit(other)

    def __rfloordiv__(self, other: Int) -> Expr:
        return lit(other) // self

    def __rfloordiv__(self, other: Float64) -> Expr:
        return lit(other) // self

    def __mod__(self, other: Expr) -> Expr:
        """`self % other` with the sign of the divisor, as Python's: an Int64
        over two integers, NULL where the divisor is 0; a Float64 when either
        side is one."""
        return self._with(_MODULO, 0, other.copy())

    def __mod__(self, other: Int) -> Expr:
        return self % lit(other)

    def __mod__(self, other: Float64) -> Expr:
        return self % lit(other)

    def __rmod__(self, other: Int) -> Expr:
        return lit(other) % self

    def __rmod__(self, other: Float64) -> Expr:
        return lit(other) % self

    def is_between(self, lower: Expr, upper: Expr, closed: String = "both") -> Expr:
        """Whether the value lies between `lower` and `upper`, a Boolean,
        NULL where the value or a bound is NULL. `closed` says which bounds
        count: "both", "left", "right" or "none"; another value is refused
        when the frame is collected (ARGUMENT_INVALID)."""
        var out = Expr(_kind=_BETWEEN, _text=closed)
        out._args.append(self.copy())
        out._args.append(lower.copy())
        out._args.append(upper.copy())
        return out^

    def is_between(self, lower: Int, upper: Int, closed: String = "both") -> Expr:
        """`is_between` with Int bounds."""
        return self.is_between(lit(lower), lit(upper), closed)

    def is_between(self, lower: Float64, upper: Float64, closed: String = "both") -> Expr:
        """`is_between` with Float64 bounds."""
        return self.is_between(lit(lower), lit(upper), closed)

    def is_between(self, lower: String, upper: String, closed: String = "both") -> Expr:
        """`is_between` with String bounds."""
        return self.is_between(lit(lower), lit(upper), closed)

    def alias(self, name: String) -> Expr:
        """This expression, with the output name `name`."""
        var out = Expr(_kind=_ALIAS, _text=name)
        out._args.append(self.copy())
        return out^

    def __getattr__[
        v: __mlir_type.`!kgen.string`
    ](self, name: StringLiteral[v]) -> Namespace[StringLiteral[v]() == "dt"]:
        """`expr.str`, the string functions, and `expr.dt`, the temporal
        ones, as in polars. Any other attribute does not compile."""
        comptime assert (
            StringLiteral[v]() == "str" or StringLiteral[v]() == "dt"
        ), "an Expr's namespaces are .str and .dt"
        return Namespace[StringLiteral[v]() == "dt"](_of=self)

    def _agg(self, op: Int) -> Expr:
        var out = Expr(_kind=_AGG, _op=op, _int=1)
        out._args.append(self.copy())
        return out^

    def sum(self) -> Expr:
        """The sum of the values, 0 when there are none (polars' sum)."""
        return self._agg(AggFn.AGG_SUM)

    def mean(self) -> Expr:
        """The mean of the values, a float64; NULL when there are none."""
        return self._agg(AggFn.AGG_MEAN)

    def median(self) -> Expr:
        """The median, a float64: the mean of the two middle values of an
        even count; NULL when there are none."""
        return self._agg(AggFn.AGG_MEDIAN)

    def quantile(self, quantile: Float64, interpolation: String = "nearest") -> Expr:
        """The `quantile` quantile, a float64, as polars computes it; NULL
        when there are none. Over the n values that are not NULL, sorted, the
        index is (n - 1) * quantile, and `interpolation` is polars' method:
        "nearest" (the default) takes the value at that index rounded half
        away from zero, "lower" the value at its floor, "higher" the value at
        its ceiling, "midpoint" the mean of those two, and "linear"
        interpolates between them (SQL's quantile_cont). Another method is
        refused when the frame is collected (EXPRESSION_UNSUPPORTED), and so
        is a `quantile` outside 0 to 1 (ARGUMENT_INVALID)."""
        var out = self._agg(AggFn.AGG_QUANTILE_CONT)
        out._float = quantile
        out._text = interpolation
        return out^

    def std(self, ddof: Int = 1) -> Expr:
        """The standard deviation, a float64: the sample one (`ddof=1`, NULL
        for one value) or the population one (`ddof=0`); NULL when there are
        none. Another `ddof` is refused when the frame is collected
        (EXPRESSION_UNSUPPORTED)."""
        return self._spread(AggFn.AGG_STDDEV_SAMP, AggFn.AGG_STDDEV_POP, ddof)

    def var(self, ddof: Int = 1) -> Expr:
        """The variance, a float64: the sample one (`ddof=1`, NULL for one
        value) or the population one (`ddof=0`); NULL when there are none.
        Another `ddof` is refused when the frame is collected
        (EXPRESSION_UNSUPPORTED)."""
        return self._spread(AggFn.AGG_VAR_SAMP, AggFn.AGG_VAR_POP, ddof)

    def _spread(self, sample: Int, population: Int, ddof: Int) -> Expr:
        # The ddof is kept for the refusal of one that is neither 0 nor 1.
        var out = self._agg(population if ddof == 0 else sample)
        out._int = Int64(ddof)
        return out^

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

    def over(
        self,
        *partition_by: String,
        order_by: List[String] = List[String](),
        descending: Bool = False,
        nulls_last: Bool = False,
        mapping_strategy: String = "group_to_rows",
    ) -> Expr:
        """This expression per partition of the columns `partition_by`: an
        aggregate inside is the aggregate of its partition, broadcast over the
        partition's rows, and a `rank` ranks within the partition. The rows
        keep their number. `order_by` (with `descending` and `nulls_last`)
        names columns of the frame and changes no aggregate: an aggregate is
        over the whole partition, as in polars. It is the order a
        `rank("ordinal")` inside breaks its ties in. `collect` refuses
        no partition key and no `order_by` (ARGUMENT_INVALID), a key named
        twice (ARGUMENT_INVALID), a column that is not there
        (COLUMN_NOT_FOUND), `over` inside `over`, and a `mapping_strategy`
        other than "group_to_rows" (EXPRESSION_UNSUPPORTED)."""
        var keys = List[String]()
        for k in partition_by:
            keys.append(k)
        return self.over(
            keys, order_by=order_by, descending=descending, nulls_last=nulls_last, mapping_strategy=mapping_strategy
        )

    def over(
        self,
        partition_by: List[String],
        *,
        order_by: List[String] = List[String](),
        descending: Bool = False,
        nulls_last: Bool = False,
        mapping_strategy: String = "group_to_rows",
    ) -> Expr:
        """`over` with the partition keys as a list."""
        # The partition keys, then the order keys, follow the expression; `_int`
        # counts the partition keys, `_bool` is `descending` and `_op` 1 for
        # `nulls_last`, for every order key.
        var out = Expr(
            _kind=_OVER, _text=mapping_strategy, _int=Int64(len(partition_by)), _bool=descending, _op=1 if nulls_last else 0
        )
        out._args.append(self.copy())
        for k in partition_by:
            out._args.append(col(k))
        for k in order_by:
            out._args.append(col(k))
        return out^

    def rank(self, method: String = "average", *, descending: Bool = False, seed: Optional[Int] = None) -> Expr:
        """The rank of each value among the frame's rows (or, inside `over`,
        its partition's), smallest first unless `descending`: "average" (the
        mean of the tied ranks, a Float64), "min", "max", "dense" or
        "ordinal" (an Int64; polars: UInt32). "ordinal" numbers the rows one
        by one, its ties in the order of the `over(order_by=...)` around it,
        else of the frame's sort. A NULL ranks NULL and takes no rank.
        `collect` refuses "ordinal" with no such order and "random", which
        breaks ties at random, a `seed`, and the rank of an aggregate
        (EXPRESSION_UNSUPPORTED), and another method (ARGUMENT_INVALID)."""
        var out = Expr(_kind=_RANK, _text=method, _bool=descending, _op=1 if seed else 0)
        out._args.append(self.copy())
        return out^


comptime ExprStringNameSpace = Namespace[False]
"""The string functions of an `Expr`, as `expr.str` (polars' name)."""

comptime ExprDateTimeNameSpace = Namespace[True]
"""The temporal functions of an `Expr`, as `expr.dt` (polars' name)."""


struct Namespace[temporal: Bool](Copyable, Movable):
    """The functions of an `Expr` under `.str` (`temporal` False) or `.dt`
    (`temporal` True), with polars' names. A function of the other namespace
    does not compile. The `.str` functions are over a String expression and
    `.dt.truncate` over a Date or a Datetime: another type is refused when
    the frame is collected (EXPRESSION_UNSUPPORTED). A NULL gives NULL, and
    the answer keeps the input's output name. The date functions
    (`dt.epoch`, `dt.total_days`, `dt.total_seconds`, `str.to_date` and
    `str.to_datetime`) are typed as komira's Python frames type them
    (komira/_temporal.mojo)."""

    var _of: Expr

    def __init__(out self, *, _of: Expr):
        self._of = _of.copy()

    def _fn(self, op: Int) -> Expr:
        var out = Expr(_kind=_STR_FN, _op=op)
        out._args.append(self._of.copy())
        return out^

    def _test(self, op: Int, pattern: String, literal: Bool) -> Expr:
        var out = Expr(_kind=_STR_OP, _op=op, _text=pattern, _bool=literal)
        out._args.append(self._of.copy())
        return out^

    def to_lowercase(self) -> Expr:
        """The string in lower case, a String (Unicode letters too)."""
        comptime assert not Self.temporal, "to_lowercase is a .str function"
        return self._fn(StringFn.STRFN_LOWER)

    def to_uppercase(self) -> Expr:
        """The string in upper case, a String (Unicode letters too)."""
        comptime assert not Self.temporal, "to_uppercase is a .str function"
        return self._fn(StringFn.STRFN_UPPER)

    def len_chars(self) -> Expr:
        """The number of characters (code points, not bytes), an Int64
        (polars: UInt32); 0 for the empty string."""
        comptime assert not Self.temporal, "len_chars is a .str function"
        return self._fn(StringFn.STRFN_LENGTH)

    def starts_with(self, prefix: String) -> Expr:
        """Whether the string starts with the text `prefix`, a Boolean; every
        string starts with the empty text."""
        comptime assert not Self.temporal, "starts_with is a .str function"
        return self._test(StringOp.STR_STARTS_WITH, prefix, True)

    def ends_with(self, suffix: String) -> Expr:
        """Whether the string ends with the text `suffix`, a Boolean; every
        string ends with the empty text."""
        comptime assert not Self.temporal, "ends_with is a .str function"
        return self._test(StringOp.STR_ENDS_WITH, suffix, True)

    def contains(self, pattern: String, *, literal: Bool = False, strict: Bool = True) -> Expr:
        """Whether the string contains the text `pattern`, a Boolean; every
        string contains the empty text. Only `literal=True` is supported: a
        regular expression (polars' default, `literal=False`) is refused when
        the frame is collected (EXPRESSION_UNSUPPORTED). `strict` checks a
        regular expression, so it changes nothing here."""
        comptime assert not Self.temporal, "contains is a .str function"
        _ = strict
        return self._test(StringOp.STR_CONTAINS, pattern, literal)

    def _strip(self, side: Int, characters: String, given: Bool) -> Expr:
        var out = Expr(_kind=_STRIP, _op=side, _text=characters, _bool=given)
        out._args.append(self._of.copy())
        return out^

    def strip_chars(self) -> Expr:
        """The string without whitespace (Unicode's White_Space, as polars
        reads it) at either end, a String."""
        comptime assert not Self.temporal, "strip_chars is a .str function"
        return self._strip(0, "", False)

    def strip_chars(self, characters: String) -> Expr:
        """The string without the characters of `characters` at either end,
        a String; the string itself when `characters` is empty."""
        comptime assert not Self.temporal, "strip_chars is a .str function"
        return self._strip(0, characters, True)

    def strip_chars_start(self) -> Expr:
        """The string without whitespace at its start, a String."""
        comptime assert not Self.temporal, "strip_chars_start is a .str function"
        return self._strip(1, "", False)

    def strip_chars_start(self, characters: String) -> Expr:
        """The string without the characters of `characters` at its start."""
        comptime assert not Self.temporal, "strip_chars_start is a .str function"
        return self._strip(1, characters, True)

    def strip_chars_end(self) -> Expr:
        """The string without whitespace at its end, a String."""
        comptime assert not Self.temporal, "strip_chars_end is a .str function"
        return self._strip(2, "", False)

    def strip_chars_end(self, characters: String) -> Expr:
        """The string without the characters of `characters` at its end."""
        comptime assert not Self.temporal, "strip_chars_end is a .str function"
        return self._strip(2, characters, True)

    def truncate(self, every: String) -> Expr:
        """Each value cut down to the start of its day (`"1d"`), of its week
        from Monday (`"1w"`) or of its month (`"1mo"`), of the input's type:
        a Date stays a Date and a Datetime keeps its unit. Another duration
        (a multiple such as `"2d"`, or another unit such as `"1h"`), and a
        Datetime with a time zone, are refused when the frame is collected
        (EXPRESSION_UNSUPPORTED)."""
        comptime assert Self.temporal, "truncate is a .dt function"
        var out = Expr(_kind=_TRUNCATE, _text=every)
        out._args.append(self._of.copy())
        return out^

    def epoch(self, time_unit: String = "us") -> Expr:
        """The count of `time_unit` ("ns", "us", "ms" or "s") since
        1970-01-01 of a Date or a Datetime, an Int64 rounded toward minus
        infinity (-0.5 s is -1 s), or of whole days ("d"), an Int32. Another
        unit, another type and a Datetime with a time zone are refused when
        the frame is collected (EXPRESSION_UNSUPPORTED)."""
        comptime assert Self.temporal, "epoch is a .dt function"
        var out = Expr(_kind=_EPOCH, _text=time_unit)
        out._args.append(self._of.copy())
        return out^

    def total_days(self, *, fractional: Bool = False) -> Expr:
        """The whole days of a Duration, an Int64 truncated toward zero; the
        Float64 length in days with `fractional=True`."""
        comptime assert Self.temporal, "total_days is a .dt function"
        var out = Expr(_kind=_TOTAL, _op=0, _bool=fractional)
        out._args.append(self._of.copy())
        return out^

    def total_seconds(self, *, fractional: Bool = False) -> Expr:
        """The whole seconds of a Duration, an Int64 truncated toward zero
        (-0.5 s is 0); the Float64 length in seconds with
        `fractional=True`."""
        comptime assert Self.temporal, "total_seconds is a .dt function"
        var out = Expr(_kind=_TOTAL, _op=1, _bool=fractional)
        out._args.append(self._of.copy())
        return out^

    def _parse(self, to_date: Bool, format: Optional[String], time_unit: String, strict: Bool) -> Expr:
        var out = Expr(_kind=_PARSE, _op=0 if to_date else 1, _text=time_unit, _bool=strict)
        out._args.append(self._of.copy())
        if format:
            out._args.append(lit(format.value()))
        return out^

    def to_date(self, format: Optional[String] = None, *, strict: Bool = True) -> Expr:
        """The text of a String column read as a Date by `format`, of `%Y`
        (four digits), `%m`, `%d` (one or two) and `%%` with any other text
        matched as it is, or as ISO 8601 `YYYY-MM-DD` when None. With
        `strict` a text that does not match, or names a day that does not
        exist, fails the query; with `strict=False` it is NULL. A time
        directive, another directive, and text that is not a column are
        refused when the frame is collected (EXPRESSION_UNSUPPORTED)."""
        comptime assert not Self.temporal, "to_date is a .str function"
        return self._parse(True, format, "us", strict)

    def to_datetime(self, format: Optional[String] = None, *, time_unit: Optional[String] = None, strict: Bool = True) -> Expr:
        """The text of a String column read as a Datetime of `time_unit`
        ("ms", "us" or "ns"; "us" when None) by `format`, as `to_date` reads
        it with `%H`, `%M`, `%S` (one or two digits) and `%.f` (a point and
        one to six digits) too, or as ISO 8601 when None: `YYYY-MM-DD`, then
        optionally `T` or a space and `HH:MM:SS[.ffffff]`."""
        comptime assert not Self.temporal, "to_datetime is a .str function"
        var unit = String("us")
        if time_unit:
            unit = time_unit.value()
        return self._parse(False, format, unit, strict)


def from_epoch(column: Expr, time_unit: String = "s") -> Expr:
    """The integer `column` read as a count of `time_unit` since 1970-01-01:
    "s", "ms" and "us" give a Datetime('us'), "ns" a Datetime('ns') and "d" a
    Date (a count outside Int32 fails the query). Another unit and a column
    that is not an integer are refused when the frame is collected
    (EXPRESSION_UNSUPPORTED). The answer keeps the column's output name."""
    var out = Expr(_kind=_FROM_EPOCH, _text=time_unit)
    out._args.append(column.copy())
    return out^


def from_epoch(column: String, time_unit: String = "s") -> Expr:
    """`from_epoch(col(column), time_unit)`."""
    return from_epoch(col(column), time_unit)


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


def when(condition: Expr) -> When:
    """The first branch of `when(...).then(...).otherwise(...)`: the value of
    the first `then` whose condition is true, else the `otherwise` value. A
    condition that is NULL is not true."""
    return When(_cases=List[Expr](), _condition=condition)


struct When(Copyable, Movable):
    """`when(condition)` before its `then`."""

    var _cases: List[Expr]
    var _condition: Expr

    def __init__(out self, *, _cases: List[Expr], _condition: Expr):
        self._cases = _cases.copy()
        self._condition = _condition.copy()

    def then(self, value: Expr) -> Then:
        """The value where the condition is true."""
        var cases = self._cases.copy()
        cases.append(self._condition.copy())
        cases.append(value.copy())
        return Then(_cases=cases^)

    def then(self, value: Int) -> Then:
        """The literal `value` where the condition is true."""
        return self.then(lit(value))

    def then(self, value: Float64) -> Then:
        """The literal `value` where the condition is true."""
        return self.then(lit(value))

    def then(self, value: String) -> Then:
        """The literal `value` where the condition is true."""
        return self.then(lit(value))

    def then(self, value: Bool) -> Then:
        """The literal `value` where the condition is true; `collect` refuses
        a Boolean branch (EXPRESSION_UNSUPPORTED)."""
        return self.then(lit(value))

    def then(self, value: NoneType) -> Then:
        """NULL where the condition is true."""
        return self.then(Expr(_kind=_NULL))


struct Then(Copyable, Movable):
    """`when(...).then(...)`: another `when`, or `otherwise`, which finishes
    the expression."""

    var _cases: List[Expr]

    def __init__(out self, *, var _cases: List[Expr]):
        self._cases = _cases^

    def when(self, condition: Expr) -> When:
        """The next branch, tried where no earlier condition is true."""
        return When(_cases=self._cases, _condition=condition)

    def otherwise(self, value: Expr) -> Expr:
        """The value where no condition is true: the finished expression,
        named after the first `then` value. The values are numbers, in
        polars' common type of them, or strings; NULL is any type. `collect`
        refuses a Boolean or another type of value, strings beside numbers,
        every value NULL, and a condition that is not a Boolean
        (EXPRESSION_UNSUPPORTED)."""
        var out = Expr(_kind=_WHEN)
        out._args = self._cases.copy()
        out._args.append(value.copy())
        return out^

    def otherwise(self, value: Int) -> Expr:
        """The literal `value` where no condition is true."""
        return self.otherwise(lit(value))

    def otherwise(self, value: Float64) -> Expr:
        """The literal `value` where no condition is true."""
        return self.otherwise(lit(value))

    def otherwise(self, value: String) -> Expr:
        """The literal `value` where no condition is true."""
        return self.otherwise(lit(value))

    def otherwise(self, value: Bool) -> Expr:
        """The literal `value` where no condition is true."""
        return self.otherwise(lit(value))

    def otherwise(self, value: NoneType) -> Expr:
        """NULL where no condition is true."""
        return self.otherwise(Expr(_kind=_NULL))
