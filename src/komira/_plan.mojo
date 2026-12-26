"""A LazyFrame's plan: its verbs over a Parquet source or a CSV or JSON
binding, as the bytes of a `komira.plan.v1.WirePlanEnvelope` for
komira_plan_stream, with a write target when the frame is written to a file.

Every node carries its output schema, which the library derives again and
compares (`PLAN_WIRE_OUTPUT_SCHEMA_DIVERGED` when they differ), so the types
here are the library's rules, as Python's komira.pl writes them:
- a column is its input field; a literal is int64, float64, string or bool and
  not nullable;
- a comparison, `&`, `|` and `~` are bool; `+`, `-` and `*` over int64 and
  float64 are float64 when either side is, int64 otherwise; `+` of two
  strings is a string (`_namespaces.string_plus`); all nullable;
- `count` and `len()` are int64 and not nullable; `mean` is float64; `sum`,
  `min` and `max` are their input's type, nullable; the four are over int64
  and float64 only (the engine's MIN and MAX answer numbers only);
- `is_null` and `is_not_null` are bool and not nullable; `fill_null` is a CASE
  of the type its branches are computed in, cast to polars' type when that
  is Int32 or Float32 (komira._types), nullable; `cast` is its target type,
  nullable when its input is or with `strict=False`, a float truncated
  before it becomes an integer;
- the `.str` and `.dt` functions are typed as `_namespaces` says, `when` as
  `_case` says, the windows (`over`, `rank`, an aggregate beside rows) as
  `_window` says, and the statistics (`median`, `std`, `var`, `quantile`) as
  `_statistics` says; `-` of two Dates or two Datetimes and `from_epoch` are
  typed as `_temporal` says.
- `//`, `%` and `is_between` are typed as `_arith` says.

A group_by's aggregates, and a select's whose expressions are aggregates and
read no column outside them, run as an Aggregate whose outputs are named
`__komira_agg_<i>`, under a Project that names them; a `sum` is 0 where the
engine's is NULL (no values), as in polars. `select`, `with_columns` and
`filter` gather the windows of their expressions and build them under their
own node (`_window`): an aggregate beside a column there is broadcast over the
rows, as in polars.

A scan of a binding reads the binding's schema with the layout it declares
(columnar or row); one that declares neither is refused (RESULT_NOT_READ), as
Python's encoder refuses it. An envelope with a write target is of version 5,
the version that carries one, or of version 7 when the target carries
partition columns; without, of version 4.

What the library would refuse for a reason a user can fix here is refused by
name first, at stage BIND: a column that is not there (COLUMN_NOT_FOUND), an
operator over a type it has no rule for, a cast, a fill_null or a when the
engine does not run, or an aggregate or a window where none may be
(EXPRESSION_UNSUPPORTED), and
two outputs of one verb with one name (NAME_DUPLICATED). An argument no verb
takes is refused at stage SETUP (ARGUMENT_INVALID).
"""

from komira_error import (
    ARGUMENT_INVALID,
    COLUMN_NOT_FOUND,
    EXPRESSION_UNSUPPORTED,
    KomiraError,
    NAME_DUPLICATED,
    RESULT_NOT_READ,
    Stage,
)
from plan_proto.plan import (
    UdfRef,
    WireAggExpr,
    WireAggFn,
    WireAggregateNode,
    WireAlias,
    WireAsofJoinNode,
    WireBinaryOp,
    WireCast,
    WireCastToVarcharNode,
    WireColRef,
    WireCorrelatedSubquery,
    WireCseRefNode,
    WireDateAdd,
    WireDistinctNode,
    WireExpr,
    WireExtract,
    WireField,
    WireFilterNode,
    WireInList,
    WireJoinNode,
    WireJsonExtract,
    WireLimitNode,
    WireMapBatchesNode,
    WireMapGet,
    WireMathFn,
    WireMathFn2,
    WireParquetSource,
    WirePartitionByNode,
    WirePartitionTopNNode,
    WirePlan,
    WirePlanEnvelope,
    WireProjectNode,
    WireRegexp,
    WireRoundDigits,
    WireScalar,
    WireScanBinding,
    WireScanNode,
    WireScanSource,
    WireSchema,
    WireSortNode,
    WireStepNode,
    WireStringFn,
    WireStringFnN,
    WireStringOp,
    WireStructField,
    WireStructFieldIdx,
    WireSubstring,
    WireTopNNode,
    WireUdfApply,
    WireUdfCall,
    WireUnaryOp,
    WireUnionNode,
    WireViewRefNode,
    WireWhen,
    WireWhenCase,
    WireWriteTarget,
)
from plan_proto.plan_vocabulary import (
    AggFn,
    BinaryOp,
    ColSide,
    DTypeCode,
    ScalarKind,
    ScalarTimeUnit,
    SourceOrientation,
    UnaryOp,
    WriteCompression,
    WriteFormat,
)
from proto_codec import encode_proto

from ._arith import arith, is_arith, spelled
from ._case import when_typed
from ._namespaces import _quoted, arguments, is_namespaced, name_of, namespaced, string_plus
from ._temporal import is_temporal, temporal_arith
from ._types import (
    ARROW_BOOL,
    ARROW_FLOAT32,
    ARROW_FLOAT64,
    ARROW_INT32,
    ARROW_INT64,
    ARROW_LARGE_STRING,
    ARROW_STRING,
    ARROW_UINT32,
    DYN_FLOAT,
    DYN_INT,
    arrow_name,
    case_types,
    dtype_of,
    invalid,
    is_num4,
    is_string,
    type_name,
    unsupported,
)
from .expr import (
    Expr,
    _AGG,
    _ALIAS,
    _BINARY,
    _BOOL,
    _CAST,
    _COL,
    _FILL,
    _FLOAT,
    _FROM_EPOCH,
    _INT,
    _IS_NOT_NULL,
    _IS_NULL,
    _LEN,
    _NOT,
    _NULL,
    _OVER,
    _RANK,
    _SLOT,
    _STRING,
    _WHEN,
)
from ._statistics import check_statistic, has_no_window, is_statistic, quantile_fraction, statistic_name
from ._window import (
    Windows,
    broadcasts,
    first_aggregate,
    gather,
    order_of,
    refuse_windows,
    resorted,
    slot_typed,
    windowed,
)

comptime FORMAT_VERSION: UInt32 = 4
"""The envelope version of a plan with no write target."""

comptime WRITE_FORMAT_VERSION: UInt32 = 5
"""The envelope version of a plan with a write target, the version that
carries one."""

comptime PARTITIONED_FORMAT_VERSION: UInt32 = 7
"""The envelope version of a plan whose write target carries partition
columns (`WireWriteTarget.partition_by`), the version that carries them
(`plan_wire.PLAN_WIRE_PARTITIONED_WRITE_MIN_VERSION`)."""

# A verb's kind.
comptime FILTER = 0
comptime SELECT = 1
comptime WITH_COLUMNS = 2
comptime AGG = 3
comptime SORT = 4
comptime HEAD = 5
comptime UNIQUE = 6
comptime DROP_NULLS = 7


@fieldwise_init
struct Options(Copyable, Movable):
    """The keywords of unique and drop_nulls: `subset` (None for every
    column), and unique's `keep` and `maintain_order`."""

    var subset: Optional[List[String]]
    var keep: String
    var maintain_order: Bool


@fieldwise_init
struct Verb(Copyable, Movable):
    """One verb of a LazyFrame, in the order it was called."""

    var kind: Int
    var exprs: List[Expr]
    var keys: List[String]
    var descending: Bool
    var nulls_last: Bool
    var n: Int
    var options: Options


def verb(
    kind: Int,
    var exprs: List[Expr],
    var keys: List[String] = List[String](),
    descending: Bool = False,
    nulls_last: Bool = False,
    n: Int = 0,
    var options: Options = Options(None, "any", False),
) -> Verb:
    return Verb(kind, exprs^, keys^, descending, nulls_last, n, options^)


def _refuse(code: StaticString, message: String) -> KomiraError:
    return KomiraError(Stage.BIND, message, code=String(code))


# --- messages, built with every field given ----------------------------------


def field(name: String, arrow: UInt32, dtype: Int, nullable: Bool) -> WireField:
    """A computed column's field; the dictionary index type is int32, as
    Python's writes it."""
    return WireField(
        name, arrow, DTypeCode(dtype), nullable, 0, 0, String(""), 4, List[Int64](), 0,
        List[String](), List[String](), List[String](), List[UInt32](), List[Bool](), List[WireField](),
    )


def _renamed(f: WireField, name: String) -> WireField:
    var out = f.copy()
    out.name = name
    return out^


def _expr(arm: Int) -> WireExpr:
    return WireExpr(
        arm, None, None, None, List[WireBinaryOp](), List[WireUnaryOp](), List[WireAlias](), List[WireInList](),
        List[WireCast](), List[WireCorrelatedSubquery](), List[WireWhen](), List[WireAggFn](), List[WireExtract](),
        List[WireMathFn](), List[WireMathFn2](), List[WireSubstring](), List[WireStringOp](), List[WireRegexp](),
        List[WireStructField](), List[WireStructFieldIdx](), List[WireMapGet](), List[WireJsonExtract](), None,
        List[WireStringFn](), List[WireStringFnN](), List[WireUdfCall](), List[WireUdfApply](),
        List[WireRoundDigits](), List[WireDateAdd](),
    )


def col_ref(name: String) -> WireExpr:
    var e = _expr(1)
    e.col_ref = WireColRef(name, ColSide(ColSide.COL_SIDE_NONE))
    return e^


def _scalar(kind: Int, dtype: Int, int_val: Int64, float_val: Float64, string_val: String, bool_val: Bool) -> WireScalar:
    return WireScalar(
        DTypeCode(dtype), int_val, float_val, string_val, bool_val, ScalarKind(kind), 0, 0, 0, 0, 0, 0,
        DTypeCode(0), 0, 0, 0, ScalarTimeUnit(ScalarTimeUnit.SCALAR_TIME_UNIT_MICRO), 0, 0,
    )


def _literal(var s: WireScalar) -> WireExpr:
    var e = _expr(3)
    e.literal = s^
    return e^


def _binary(op: Int, var left: WireExpr, var right: WireExpr) -> WireExpr:
    var e = _expr(4)
    var l = List[WireExpr]()
    l.append(left^)
    var r = List[WireExpr]()
    r.append(right^)
    e.binary_op.append(WireBinaryOp(BinaryOp(op), l^, r^))
    return e^


def _unary(op: Int, var child: WireExpr) -> WireExpr:
    var e = _expr(5)
    var c = List[WireExpr]()
    c.append(child^)
    e.unary_op.append(WireUnaryOp(UnaryOp(op), c^))
    return e^


def _alias(var child: WireExpr, name: String) -> WireExpr:
    var e = _expr(6)
    var c = List[WireExpr]()
    c.append(child^)
    e.alias_.append(WireAlias(c^, name))
    return e^


def _zero_when_null(slot: String, var zero: WireExpr) -> WireExpr:
    """`slot`, or `zero` where it is NULL."""
    return when_null(col_ref(slot), zero^)


def cast_to(var child: WireExpr, arrow: UInt32, try_cast: Bool = False) -> WireExpr:
    """`child` cast to the Arrow type `arrow` (a string carries no DType)."""
    var e = _expr(8)
    var c = List[WireExpr]()
    c.append(child^)
    var dtype = 0 if arrow == ARROW_STRING else Int(arrow)
    e.cast.append(WireCast(c^, DTypeCode(dtype), arrow, 0, 0, try_cast))
    return e^


def when_null(var value: WireExpr, var fill: WireExpr) -> WireExpr:
    """`value`, or `fill` where `value` is NULL."""
    var cond = List[WireExpr]()
    cond.append(_unary(UnaryOp.UN_IS_NULL, value.copy()))
    var result = List[WireExpr]()
    result.append(fill^)
    var cases = List[WireWhenCase]()
    cases.append(WireWhenCase(cond^, result^))
    var default = List[WireExpr]()
    default.append(value^)
    var e = _expr(10)
    e.when.append(WireWhen(cases^, default^))
    return e^


def _plan(var fields: List[WireField], arm: Int) -> WirePlan:
    return WirePlan(
        WireSchema(fields^, List[String](), List[String]()), arm, List[WireScanNode](), List[WireFilterNode](),
        List[WireProjectNode](), List[WireAggregateNode](), List[WireJoinNode](), List[WireSortNode](),
        List[WireLimitNode](), List[WireDistinctNode](), List[WireTopNNode](), List[WireUnionNode](),
        List[WirePartitionByNode](), List[WirePartitionTopNNode](), List[WireAsofJoinNode](),
        Optional[WireViewRefNode](None), Optional[WireCseRefNode](None), List[WireCastToVarcharNode](),
        List[WireMapBatchesNode](), Optional[WireStepNode](None),
    )


def _child(var plan: WirePlan) -> List[WirePlan]:
    var c = List[WirePlan]()
    c.append(plan^)
    return c^


# --- expressions ---------------------------------------------------------------


@fieldwise_init
struct Typed(Copyable, Movable):
    """An expression's wire form and the field it gives."""

    var expr: WireExpr
    var field: WireField


def output_name(e: Expr) -> String:
    """The polars output name of `e`."""
    if e._kind == _COL or e._kind == _ALIAS:
        return e._text
    if e._kind == _LEN:
        return "len"
    if e._kind == _INT or e._kind == _FLOAT or e._kind == _STRING or e._kind == _BOOL or e._kind == _NULL:
        return "literal"
    if e._kind == _WHEN:
        return output_name(e._args[1])
    return output_name(e._args[0])


def describe(e: Expr) -> String:
    """`e` in polars' spelling, for a refusal."""
    if e._kind == _COL:
        return String('col("') + e._text + '")'
    if e._kind == _INT:
        return String(e._int)
    if e._kind == _FLOAT:
        return String(e._float)
    if e._kind == _STRING:
        return String('"') + e._text + '"'
    if e._kind == _BOOL:
        return "true" if e._bool else "false"
    if e._kind == _NOT:
        return "~" + describe(e._args[0])
    if e._kind == _ALIAS:
        return describe(e._args[0]) + '.alias("' + e._text + '")'
    if e._kind == _LEN:
        return "len()"
    if e._kind == _AGG:
        return describe(e._args[0]) + "." + _agg_name(e._op) + "()"
    if e._kind == _IS_NULL:
        return describe(e._args[0]) + ".is_null()"
    if e._kind == _IS_NOT_NULL:
        return describe(e._args[0]) + ".is_not_null()"
    if e._kind == _FILL:
        return describe(e._args[0]) + ".fill_null(" + (describe(e._args[1]) if len(e._args) > 1 else "") + ")"
    if e._kind == _CAST:
        return describe(e._args[0]) + '.cast("' + e._text + '")'
    if e._kind == _FROM_EPOCH:
        return "from_epoch(" + describe(e._args[0]) + ", " + arguments(e) + ")"
    if is_arith(e):
        return spelled(e)
    if is_namespaced(e):
        return describe(e._args[0]) + "." + name_of(e) + "(" + arguments(e) + ")"
    if e._kind == _NULL:
        return "None"
    if e._kind == _WHEN:
        var text = String("")
        for i in range(len(e._args) // 2):
            text += "when(" + describe(e._args[2 * i]) + ").then(" + describe(e._args[2 * i + 1]) + ")."
        return text + "otherwise(" + describe(e._args[len(e._args) - 1]) + ")"
    if e._kind == _OVER:
        var keys = String("")
        for i in range(1, len(e._args)):
            if i == 1 + Int(e._int):
                keys += "order_by=[" if i == 1 else ", order_by=["
            elif i > 1:
                keys += ", "
            keys += '"' + e._args[i]._text + '"'
        return describe(e._args[0]) + ".over(" + keys + ("]" if len(e._args) > 1 + Int(e._int) else "") + ")"
    if e._kind == _RANK:
        return describe(e._args[0]) + ".rank(" + _quoted(e._text) + (", descending=True" if e._bool else "") + ")"
    if e._kind == _SLOT:
        return describe(e._args[0])
    return "(" + describe(e._args[0]) + " " + _op_name(e._op) + " " + describe(e._args[1]) + ")"


def _op_name(op: Int) -> String:
    if op == BinaryOp.BIN_EQ:
        return "=="
    if op == BinaryOp.BIN_NE:
        return "!="
    if op == BinaryOp.BIN_LT:
        return "<"
    if op == BinaryOp.BIN_LE:
        return "<="
    if op == BinaryOp.BIN_GT:
        return ">"
    if op == BinaryOp.BIN_GE:
        return ">="
    if op == BinaryOp.BIN_AND:
        return "&"
    if op == BinaryOp.BIN_OR:
        return "|"
    if op == BinaryOp.BIN_ADD:
        return "+"
    if op == BinaryOp.BIN_SUB:
        return "-"
    return "*"


def _agg_name(op: Int) -> String:
    if op == AggFn.AGG_SUM:
        return "sum"
    if op == AggFn.AGG_MEAN:
        return "mean"
    if op == AggFn.AGG_MIN:
        return "min"
    if op == AggFn.AGG_MAX:
        return "max"
    if has_no_window(op):
        return statistic_name(op)
    return "count"


def _is_number(f: WireField) -> Bool:
    return f.arrow_type_id == ARROW_INT64 or f.arrow_type_id == ARROW_FLOAT64


def _is_aggregate(e: Expr) -> Bool:
    """Whether `e` is an aggregate or `len()`, under any aliases."""
    if e._kind == _ALIAS:
        return _is_aggregate(e._args[0])
    return e._kind == _AGG or e._kind == _LEN


def _reads_a_column(e: Expr) -> Bool:
    """Whether `e` reads a column of the frame: names one, or is a window,
    which reads the frame's rows."""
    if e._kind == _COL or e._kind == _OVER or e._kind == _RANK:
        return True
    for a in e._args:
        if _reads_a_column(a):
            return True
    return False


def _find(fields: List[WireField], name: String) raises KomiraError -> WireField:
    for f in fields:
        if f.name == name:
            return f.copy()
    var names = String("")
    for i in range(len(fields)):
        if i > 0:
            names += ", "
        names += fields[i].name
    raise _refuse(COLUMN_NOT_FOUND, String('column "') + name + '" not found; the columns are: ' + names)


def scalar(e: Expr, fields: List[WireField]) raises KomiraError -> Typed:
    """`e`, which holds no aggregate, over the columns `fields`."""
    if e._kind == _COL:
        return Typed(col_ref(e._text), _find(fields, e._text))
    if e._kind == _INT:
        return Typed(_literal(_scalar(ScalarKind.SCALAR_KIND_DTYPE, DTypeCode._DT_INT64, e._int, 0, "", False)), field("literal", ARROW_INT64, DTypeCode._DT_INT64, False))
    if e._kind == _FLOAT:
        return Typed(_literal(_scalar(ScalarKind.SCALAR_KIND_DTYPE, DTypeCode._DT_FLOAT64, 0, e._float, "", False)), field("literal", ARROW_FLOAT64, DTypeCode._DT_FLOAT64, False))
    if e._kind == _STRING:
        return Typed(_literal(_scalar(ScalarKind.SCALAR_KIND_STRING, 0, 0, 0, e._text, False)), field("literal", ARROW_STRING, 0, False))
    if e._kind == _BOOL:
        return Typed(_literal(_scalar(ScalarKind.SCALAR_KIND_DTYPE, DTypeCode._DT_BOOL, 0, 0, "", e._bool)), field("literal", ARROW_BOOL, DTypeCode._DT_BOOL, False))
    if e._kind == _ALIAS:
        var inner = scalar(e._args[0], fields)
        return Typed(_alias(inner.expr.copy(), e._text), _renamed(inner.field, e._text))
    if e._kind == _NOT:
        var inner = scalar(e._args[0], fields)
        if inner.field.arrow_type_id != ARROW_BOOL:
            raise _refuse(EXPRESSION_UNSUPPORTED, "~ negates a Boolean expression; " + describe(e._args[0]) + " is " + type_name(inner.field))
        return Typed(_unary(UnaryOp.UN_NOT, inner.expr.copy()), field("not", ARROW_BOOL, DTypeCode._DT_BOOL, True))
    if e._kind == _BINARY:
        var left = scalar(e._args[0], fields)
        var right = scalar(e._args[1], fields)
        var op = e._op
        if op == BinaryOp.BIN_AND or op == BinaryOp.BIN_OR:
            if left.field.arrow_type_id != ARROW_BOOL or right.field.arrow_type_id != ARROW_BOOL:
                raise _refuse(
                    EXPRESSION_UNSUPPORTED,
                    describe(e) + ": " + _op_name(op) + " combines Boolean expressions, not " + type_name(left.field) + " and " + type_name(right.field),
                )
            return Typed(_binary(op, left.expr.copy(), right.expr.copy()), field("expr", ARROW_BOOL, DTypeCode._DT_BOOL, True))
        if op == BinaryOp.BIN_ADD and (is_string(left.field.arrow_type_id) or is_string(right.field.arrow_type_id)):
            if not is_string(left.field.arrow_type_id) or not is_string(right.field.arrow_type_id):
                raise _refuse(
                    EXPRESSION_UNSUPPORTED,
                    describe(e) + ": + joins two String expressions, not " + type_name(left.field) + " and " + type_name(right.field),
                )
            var literals = e._args[0]._kind == _STRING and e._args[1]._kind == _STRING
            return Typed(
                string_plus(left.expr, e._args[0]._kind == _STRING, right.expr, e._args[1]._kind == _STRING),
                field("string_fn_n" if literals else "case", ARROW_STRING, 0, True),
            )
        if op == BinaryOp.BIN_ADD or op == BinaryOp.BIN_SUB or op == BinaryOp.BIN_MUL:
            if op != BinaryOp.BIN_MUL and (is_temporal(left.field.arrow_type_id) or is_temporal(right.field.arrow_type_id)):
                return temporal_arith(op, left, right)
            if not _is_number(left.field) or not _is_number(right.field):
                raise _refuse(
                    EXPRESSION_UNSUPPORTED,
                    describe(e) + ": " + _op_name(op) + " computes over Int64 and Float64, not " + type_name(left.field) + " and " + type_name(right.field),
                )
            if left.field.arrow_type_id == ARROW_FLOAT64 or right.field.arrow_type_id == ARROW_FLOAT64:
                return Typed(_binary(op, left.expr.copy(), right.expr.copy()), field("expr", ARROW_FLOAT64, DTypeCode._DT_FLOAT64, True))
            return Typed(_binary(op, left.expr.copy(), right.expr.copy()), field("expr", ARROW_INT64, DTypeCode._DT_INT64, True))
        return Typed(_binary(op, left.expr.copy(), right.expr.copy()), field("expr", ARROW_BOOL, DTypeCode._DT_BOOL, True))
    if e._kind == _IS_NULL or e._kind == _IS_NOT_NULL:
        var inner = scalar(e._args[0], fields)
        var op = UnaryOp.UN_IS_NULL if e._kind == _IS_NULL else UnaryOp.UN_IS_NOT_NULL
        var name = "is_null" if e._kind == _IS_NULL else "is_not_null"
        return Typed(_unary(op, inner.expr.copy()), field(name, ARROW_BOOL, DTypeCode._DT_BOOL, False))
    if e._kind == _FILL:
        return _fill(e, fields)
    if e._kind == _CAST:
        return _cast(e, fields)
    if is_arith(e):
        return arith(e, fields)
    if is_namespaced(e):
        return namespaced(e, fields)
    if e._kind == _WHEN:
        return when_typed(e, fields)
    if e._kind == _SLOT:
        return slot_typed(e, fields)
    raise _refuse(
        EXPRESSION_UNSUPPORTED,
        describe(e) + " is an aggregate; aggregates go in group_by(...).agg(...), or in a select of aggregates only",
    )


def _kind(e: Expr, t: Typed) -> UInt32:
    """The kind of a branch of fill_null: an Int literal that Int32 holds,
    or a Float64 literal, is dynamic; anything else is its Arrow type."""
    if e._kind == _INT and e._int >= -(1 << 31) and e._int < (1 << 31):
        return DYN_INT
    if e._kind == _FLOAT:
        return DYN_FLOAT
    return t.field.arrow_type_id


def _to_work(e: Expr, t: Typed, k: UInt32, work: UInt32) -> WireExpr:
    """The branch `t` of kind `k` as a value of the type `work`."""
    if k == DYN_INT and work == ARROW_FLOAT64:
        return _literal(_scalar(ScalarKind.SCALAR_KIND_DTYPE, DTypeCode._DT_FLOAT64, 0, Float64(e._int), "", False))
    if k == work or k == DYN_INT or k == DYN_FLOAT or work == ARROW_STRING:
        return t.expr.copy()
    return cast_to(t.expr.copy(), work)


def fill_typed(ve: Expr, value: Typed, fe: Expr, fill: Typed) raises KomiraError -> Typed:
    """The expression `ve`, typed `value`, or `fe`, typed `fill`, where it is
    NULL: a CASE computed in the work type of the two, cast to polars'
    type when that differs."""
    var kv = _kind(ve, value)
    var kf = _kind(fe, fill)
    var kinds = List[UInt32]()
    kinds.append(kf)
    kinds.append(kv)
    var types = case_types(kinds, "fill_null")
    var work = types[0]
    var final = types[1]
    var built = when_null(_to_work(ve, value, kv, work), _to_work(fe, fill, kf, work))
    if work == ARROW_STRING:
        # A string CASE is typed by its first result, the fill.
        return Typed(built^, field("case", fill.field.arrow_type_id, 0, True))
    if work == final:
        return Typed(built^, field("case", work, Int(work), True))
    return Typed(cast_to(built^, final), field("case", final, Int(final), True))


def _fill(e: Expr, fields: List[WireField]) raises KomiraError -> Typed:
    if e._bool:
        raise unsupported(
            "fill_null: strategy= and limit= fill from neighbouring rows, which a plan does not order; fill with a value: fill_null(value)"
        )
    if len(e._args) < 2:
        raise invalid("fill_null needs a value")
    return fill_typed(e._args[0], scalar(e._args[0], fields), e._args[1], scalar(e._args[1], fields))


def _cast(e: Expr, fields: List[WireField]) raises KomiraError -> Typed:
    """`e`'s child cast to its dtype, where the engine runs that cast: among
    Int32, Int64, Float32 and Float64 (a float truncated first), from a
    narrower integer to one of those, and between those and String."""
    var target = dtype_of(e._text)
    var child = scalar(e._args[0], fields)
    var source = child.field.arrow_type_id
    if source == target or (is_string(source) and target == ARROW_STRING):
        return child^
    var small = source == 2 or source == 3 or source == 6 or source == 7 or source == ARROW_UINT32
    var runs = (
        (is_num4(source) and is_num4(target))
        or (small and is_num4(target) and not (source == ARROW_UINT32 and target == ARROW_INT32))
        or (is_num4(source) and target == ARROW_STRING)
        or (is_string(source) and is_num4(target))
    )
    if not runs:
        raise unsupported("cast: a cast from " + arrow_name(source) + " to " + arrow_name(target) + " is not supported yet")
    var inner = child.expr.copy()
    var name = child.field.name
    if (source == ARROW_FLOAT32 or source == ARROW_FLOAT64) and (target == ARROW_INT32 or target == ARROW_INT64):
        inner = _unary(UnaryOp.UN_TRUNC, inner^)
        name = "trunc"
    var try_cast = not e._bool
    var f = field(name, target, 0 if target == ARROW_STRING else Int(target), child.field.nullable or try_cast)
    return Typed(cast_to(inner^, target, try_cast), f^)


def item(e: Expr, fields: List[WireField]) raises KomiraError -> Typed:
    """`e` as an output column: a column by its own name is itself, and
    anything else is aliased to its output name."""
    var t = scalar(e, fields)
    if e._kind == _COL or e._kind == _ALIAS:
        return t^
    var name = output_name(e)
    return Typed(_alias(t.expr.copy(), name), _renamed(t.field, name))


def _check_unique(verb_name: String, names: List[String]) raises KomiraError:
    for i in range(len(names)):
        for j in range(i):
            if names[i] == names[j]:
                raise _refuse(
                    NAME_DUPLICATED,
                    verb_name + ': the output name "' + names[i] + '" is given twice; rename one with .alias(...)',
                )


# --- verbs ---------------------------------------------------------------------


@fieldwise_init
struct Node(Copyable, Movable):
    """A plan and the fields it gives."""

    var plan: WirePlan
    var fields: List[WireField]


def _scan(var source: WireScanSource, var fields: List[WireField], layout: Int) -> Node:
    """The scan of `source`, whose columns are `fields`, read in the layout
    `layout` (a SourceOrientation)."""
    var node = WireScanNode(
        source^, True, WireSchema(fields.copy(), List[String](), List[String]()), False,
        List[String](), False, List[WireExpr](), False, 0, SourceOrientation(layout), False,
    )
    var plan = _plan(fields.copy(), 1)
    plan.scan.append(node^)
    return Node(plan^, fields^)


def scan(var source: WireParquetSource) -> Node:
    """The scan of `source`: its file columns, then its partition columns."""
    var fields = List[WireField]()
    if source.schema:
        for f in source.schema.value().fields:
            fields.append(f.copy())
    for f in source.partition_cols:
        fields.append(f.copy())
    return _scan(WireScanSource(1, source^, None), fields^, SourceOrientation.SOURCE_KIND_COLUMNAR)


def scan_binding(var binding: WireScanBinding) raises KomiraError -> Node:
    """The scan of the CSV or JSON file `binding` describes: its columns, in
    the layout it declares. A binding that declares neither the columnar nor
    the row layout is refused (RESULT_NOT_READ)."""
    var layout = binding.orientation.value
    if layout != SourceOrientation.SOURCE_KIND_COLUMNAR and layout != SourceOrientation.SOURCE_KIND_ROW:
        raise KomiraError(
            Stage.BIND,
            String("the binding of ") + binding.name + " declares no columnar or row layout (orientation "
            + String(layout) + "), so its scan cannot be built",
            code=String(RESULT_NOT_READ),
        )
    var fields = List[WireField]()
    if binding.schema:
        for f in binding.schema.value().fields:
            fields.append(f.copy())
    return _scan(WireScanSource(2, None, binding^), fields^, layout)


def filter(var input: Node, predicates: List[Expr]) raises KomiraError -> Node:
    """The rows where every one of `predicates` is true."""
    if len(predicates) == 0:
        raise _refuse(EXPRESSION_UNSUPPORTED, "filter needs at least one predicate")
    var predicate = predicates[0].copy()
    for i in range(1, len(predicates)):
        predicate = predicate & predicates[i]
    var w = Windows("filter", input.fields, List[String]())
    var t = scalar(gather(predicate, w, List[String](), False), w.fields())
    if t.field.arrow_type_id != ARROW_BOOL:
        raise _refuse(
            EXPRESSION_UNSUPPORTED,
            "filter keeps the rows where a Boolean expression is true; " + describe(predicate) + " is " + type_name(t.field),
        )
    var p = List[WireExpr]()
    p.append(t.expr.copy())
    if not w.gathered():
        var plan = _plan(input.fields.copy(), 2)
        plan.filter.append(WireFilterNode(p^, _child(input.plan.copy()), False, None))
        return Node(plan^, input.fields.copy())
    # The rows where the predicate over the windows is true, then the frame's
    # columns.
    var order = order_of(input.plan)
    var items = List[Typed]()
    for f in input.fields:
        items.append(Typed(col_ref(f.name), f.copy()))
    var below = windowed(input^, w)
    var plan = _plan(below.fields.copy(), 2)
    plan.filter.append(WireFilterNode(p^, _child(below.plan.copy()), False, None))
    return resorted(_project(Node(plan^, below.fields.copy()), items^), order)


def _project(var input: Node, var items: List[Typed]) -> Node:
    var exprs = List[WireExpr]()
    var fields = List[WireField]()
    for t in items:
        exprs.append(t.expr.copy())
        fields.append(t.field.copy())
    var plan = _plan(fields.copy(), 3)
    plan.project.append(WireProjectNode(exprs^, _child(input.plan.copy()), False, False, None))
    return Node(plan^, fields^)


def select(var input: Node, exprs: List[Expr]) raises KomiraError -> Node:
    if len(exprs) == 0:
        raise _refuse(EXPRESSION_UNSUPPORTED, "select needs at least one expression")
    var aggregates = 0
    var reads = False
    var held = Optional[Expr](None)
    var broadcast = False
    var names = List[String]()
    for e in exprs:
        if _is_aggregate(e):
            aggregates += 1
        if _reads_a_column(e) or _is_aggregate(e):
            reads = True
        if not held:
            held = first_aggregate(e)
        broadcast = broadcast or broadcasts(e)
        names.append(output_name(e))
    _check_unique("select", names)
    if not reads:
        raise _refuse(
            EXPRESSION_UNSUPPORTED,
            "select of literals only has no column to give its rows; select a column with them, or use with_columns",
        )
    if held and not broadcast:
        # Aggregates that read no column beside them: one row.
        if aggregates == len(exprs):
            return aggregate(input^, List[String](), exprs, "select")
        if aggregates > 0:
            raise _refuse(
                EXPRESSION_UNSUPPORTED,
                "select mixes aggregates with other expressions; put the aggregates in group_by(...).agg(...)",
            )
        raise _refuse(
            EXPRESSION_UNSUPPORTED,
            describe(held.value()) + " is an aggregate; aggregates go in group_by(...).agg(...), or in a select of aggregates only",
        )
    var w = Windows("select", input.fields, names)
    var items = List[Typed]()
    for e in exprs:
        var g = gather(e, w, List[String](), False)
        items.append(item(g, w.fields()))
    if not w.gathered():
        return _project(input^, items^)
    var order = order_of(input.plan)
    return resorted(_project(windowed(input^, w), items^), order)


def with_columns(var input: Node, exprs: List[Expr]) raises KomiraError -> Node:
    var names = List[String]()
    for e in exprs:
        names.append(output_name(e))
    var w = Windows("with_columns", input.fields, names)
    var added = List[Typed]()
    for e in exprs:
        var g = gather(e, w, List[String](), False)
        added.append(item(g, w.fields()))
    _check_unique("with_columns", names)
    var items = List[Typed]()
    for f in input.fields:
        var replaced = False
        for i in range(len(names)):
            if names[i] == f.name:
                items.append(added[i].copy())
                replaced = True
        if not replaced:
            items.append(Typed(col_ref(f.name), f.copy()))
    for i in range(len(names)):
        var present = False
        for f in input.fields:
            if f.name == names[i]:
                present = True
        if not present:
            items.append(added[i].copy())
    if not w.gathered():
        return _project(input^, items^)
    var order = order_of(input.plan)
    return resorted(_project(windowed(input^, w), items^), order)


@fieldwise_init
struct _Agg(Copyable, Movable):
    var wire: WireAggExpr
    var slot: WireField
    var out: Typed


def _one_agg(e: Expr, index: Int, fields: List[WireField], verb_name: String) raises KomiraError -> _Agg:
    refuse_windows(e, verb_name, False)
    var name = output_name(e)
    var inner = e.copy()
    while inner._kind == _ALIAS:
        var under = inner._args[0].copy()
        inner = under^
    var slot = String("__komira_agg_") + String(index)
    if inner._kind == _LEN:
        var f = field(slot, ARROW_INT64, DTypeCode._DT_INT64, False)
        var wire = WireAggExpr(AggFn(AggFn.AGG_COUNT), False, List[WireExpr](), False, List[WireExpr](), False, List[WireExpr](), False, List[WireExpr](), True, slot)
        return _Agg(wire^, f.copy(), Typed(_alias(col_ref(slot), name), _renamed(f, name)))
    if inner._kind != _AGG:
        raise _refuse(
            EXPRESSION_UNSUPPORTED,
            "agg takes aggregates; " + describe(e) + " is not one: aggregate it with .sum(), .mean(), .min(), .max() or .count()",
        )
    var child = scalar(inner._args[0], fields)
    var op = inner._op
    check_statistic(inner)
    var f: WireField
    if op == AggFn.AGG_COUNT:
        f = field(slot, ARROW_INT64, DTypeCode._DT_INT64, False)
    elif not _is_number(child.field):
        # sum and the statistics need numbers; the engine's MIN and MAX too.
        raise _refuse(
            EXPRESSION_UNSUPPORTED,
            describe(inner) + ": " + _agg_name(op) + " is over Int64 and Float64 columns, not " + type_name(child.field),
        )
    elif is_statistic(op):
        f = field(slot, ARROW_FLOAT64, DTypeCode._DT_FLOAT64, True)
    else:
        f = _renamed(child.field, slot)
        f.nullable = True
    var c = List[WireExpr]()
    c.append(child.expr.copy())
    var fraction = quantile_fraction(inner)
    var wire = WireAggExpr(AggFn(op), True, c^, op == AggFn.AGG_QUANTILE_CONT, fraction^, False, List[WireExpr](), False, List[WireExpr](), True, slot)
    if op != AggFn.AGG_SUM:
        return _Agg(wire^, f.copy(), Typed(_alias(col_ref(slot), name), _renamed(f, name)))
    var zero: WireExpr
    var out: WireField
    if f.arrow_type_id == ARROW_FLOAT64:
        zero = _literal(_scalar(ScalarKind.SCALAR_KIND_DTYPE, DTypeCode._DT_FLOAT64, 0, 0, "", False))
        out = field(name, ARROW_FLOAT64, DTypeCode._DT_FLOAT64, True)
    else:
        zero = _literal(_scalar(ScalarKind.SCALAR_KIND_DTYPE, DTypeCode._DT_INT64, 0, 0, "", False))
        out = field(name, ARROW_INT64, DTypeCode._DT_INT64, True)
    return _Agg(wire^, f^, Typed(_alias(_zero_when_null(slot, zero^), name), out^))


def aggregate(var input: Node, keys: List[String], aggs: List[Expr], verb_name: String = "agg") raises KomiraError -> Node:
    """`aggs` over the groups of `keys` (one group when there are none): an
    Aggregate, then the Project that names its outputs. `verb_name` names
    the verb in a refusal of a window."""
    if len(aggs) == 0:
        raise _refuse(EXPRESSION_UNSUPPORTED, "agg needs at least one aggregate")
    var names = List[String]()
    var group_by = List[WireExpr]()
    var agg_fields = List[WireField]()
    var items = List[Typed]()
    for k in keys:
        var f = _find(input.fields, k)
        names.append(k)
        group_by.append(col_ref(k))
        agg_fields.append(f.copy())
        items.append(Typed(col_ref(k), f^))
    var agg_exprs = List[WireAggExpr]()
    for i in range(len(aggs)):
        names.append(output_name(aggs[i]))
        var a = _one_agg(aggs[i], i, input.fields, verb_name)
        agg_exprs.append(a.wire.copy())
        agg_fields.append(a.slot.copy())
        items.append(a.out.copy())
    _check_unique("agg", names)
    var plan = _plan(agg_fields.copy(), 4)
    plan.aggregate.append(WireAggregateNode(group_by^, agg_exprs^, _child(input.plan.copy()), False, 0, False, None))
    return _project(Node(plan^, agg_fields^), items^)


def sort(var input: Node, keys: List[String], descending: Bool, nulls_last: Bool) raises KomiraError -> Node:
    if len(keys) == 0:
        raise _refuse(EXPRESSION_UNSUPPORTED, "sort needs at least one column")
    var desc = List[Bool]()
    var nulls_first = List[Bool]()
    for k in keys:
        _ = _find(input.fields, k)
        desc.append(descending)
        nulls_first.append(not nulls_last)
    var plan = _plan(input.fields.copy(), 6)
    plan.sort.append(WireSortNode(keys.copy(), desc^, nulls_first^, _child(input.plan.copy())))
    return Node(plan^, input.fields.copy())


def head(var input: Node, n: Int) raises KomiraError -> Node:
    if n < 0:
        raise KomiraError(Stage.SETUP, String("head takes a row count of 0 or more, not ") + String(n), code=String(ARGUMENT_INVALID))
    var plan = _plan(input.fields.copy(), 7)
    plan.limit.append(WireLimitNode(Int64(n), 0, _child(input.plan.copy())))
    return Node(plan^, input.fields.copy())


def write_target(path: String, file_format: Int, codec: Int) -> WireWriteTarget:
    """A write of the plan's rows to the file `path`, as `file_format` (a
    WriteFormat) compressed with `codec` (a WriteCompression)."""
    return write_target(path, file_format, codec, List[String]())


def write_target(path: String, file_format: Int, codec: Int, var partition_by: List[String]) -> WireWriteTarget:
    """A write of the plan's rows to `path`, as `file_format` (a WriteFormat)
    compressed with `codec` (a WriteCompression): a file, or with
    `partition_by` not empty a Hive-partitioned directory with one level per
    column, in order."""
    return WireWriteTarget(path, WriteFormat(file_format), WriteCompression(codec), partition_by^)


def envelope(var node: Node, var target: Optional[WireWriteTarget] = None) -> WirePlanEnvelope:
    """The envelope of `node`'s plan: of version 4, of version 5 with
    `target`, or of version 7 with a `target` that carries partition
    columns."""
    var version = FORMAT_VERSION
    if target:
        version = PARTITIONED_FORMAT_VERSION if len(target.value().partition_by) > 0 else WRITE_FORMAT_VERSION
    return WirePlanEnvelope(version, node.plan.copy(), target^, List[UdfRef]())


def encode(var node: Node, var target: Optional[WireWriteTarget] = None) raises -> List[UInt8]:
    """The envelope bytes of `node`'s plan, with `target` when one is given."""
    return encode_proto(envelope(node^, target^))
