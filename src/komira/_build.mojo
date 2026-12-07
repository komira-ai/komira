"""A LazyFrame's verbs as a plan over its scan, and the verbs that drop rows:
`unique` and `drop_nulls`, built as komira's Python frames build them
(python/komira/pl/_frame.py), with their refusals.

- `drop_nulls`: a Filter keeping the rows where every column of the subset
  (every column when none is given) is not NULL. A NaN is not NULL.
- `unique`: over every column with `keep="any"`, a Distinct; otherwise a
  window per value of the subset, partitioned by the subset, under a Filter
  and the Project that keeps the frame's columns: `keep="any"` keeps the row
  numbered 1 (`row_number`, ordered by the subset's first column),
  `keep="none"` the rows whose value no other row has (a `count` of 1). A
  NULL is equal to a NULL in a partition. A sort just under it is dropped,
  as its order is lost.
"""

from komira_error import KomiraError
from plan_proto.plan import (
    WireDistinctNode,
    WireField,
    WireFrame,
    WireParquetSource,
    WirePartitionByNode,
    WirePartitionExpr,
)
from plan_proto.plan_vocabulary import DTypeCode, FrameBound, FrameUnits, ScalarKind, WindowFn

from ._plan import (
    AGG,
    DROP_NULLS,
    FILTER,
    Node,
    Options,
    SELECT,
    SORT,
    Typed,
    UNIQUE,
    Verb,
    WITH_COLUMNS,
    _child,
    _find,
    _plan,
    _project,
    _scalar,
    aggregate,
    col_ref,
    field,
    filter,
    head,
    scan,
    select,
    sort,
    with_columns,
)
from ._types import ARROW_INT64, invalid, unsupported
from .expr import Expr, col, lit


def _quoted(s: String) -> String:
    return "'" + s + "'"


def _names(fields: List[WireField]) -> List[String]:
    var out = List[String]()
    for f in fields:
        out.append(f.name)
    return out^


def _has(names: List[String], name: String) -> Bool:
    for n in names:
        if n == name:
            return True
    return False


def keys_of(verb_name: String, names: List[String], fields: List[WireField]) raises KomiraError -> List[String]:
    """The key columns `names` of a frame of `fields`: at least one, each a
    column of the frame (COLUMN_NOT_FOUND), none named twice."""
    if len(names) == 0:
        raise invalid(verb_name + " needs at least one column")
    var out = List[String]()
    for n in names:
        _ = _find(fields, n)
        if _has(out, n):
            raise invalid(verb_name + ": the column " + _quoted(n) + " is named more than once")
        out.append(n)
    return out^


def drop_nulls(var input: Node, subset: Optional[List[String]]) raises KomiraError -> Node:
    """The rows with no NULL in the columns `subset`, every column when it is
    None; an empty subset keeps every row."""
    var names = subset.value().copy() if subset else _names(input.fields)
    if len(names) == 0:
        return input^
    var predicates = List[Expr]()
    for n in names:
        predicates.append(col(n).is_not_null())
    return filter(input^, predicates)


def _slot(base: String, index: Int, mut taken: List[String]) -> String:
    """`<base>_<index>`, prefixed with `_` until no column has the name."""
    var name = base + "_" + String(index)
    while _has(taken, name):
        name = "_" + name
    taken.append(name)
    return name


def _window(var input: Node, keys: List[String], func: Int, column: String, name: String, order: Optional[String]) -> Node:
    """`input` with the int64 column `name` appended: the window `func` of
    `column` over the partitions of `keys`, ordered by `order` (its frame up
    to the row) or unordered (its frame the whole partition)."""
    var frame: WireFrame
    var order_keys = List[String]()
    var descending = List[Bool]()
    if order:
        order_keys.append(order.value())
        descending.append(False)
        frame = WireFrame(
            FrameUnits(FrameUnits.FRAME_UNITS_RANGE), FrameBound(FrameBound.FRAME_BOUND_UNBOUNDED_PRECEDING), 0,
            FrameBound(FrameBound.FRAME_BOUND_CURRENT_ROW), 0,
        )
    else:
        frame = WireFrame(
            FrameUnits(FrameUnits.FRAME_UNITS_ROWS), FrameBound(FrameBound.FRAME_BOUND_UNBOUNDED_PRECEDING), 0,
            FrameBound(FrameBound.FRAME_BOUND_UNBOUNDED_FOLLOWING), 0,
        )
    var exprs = List[WirePartitionExpr]()
    exprs.append(
        WirePartitionExpr(
            WindowFn(func), column, 0, Optional(_scalar(ScalarKind.SCALAR_KIND_DTYPE, 0, 0, 0, "", False)), False,
            Optional(frame^), name,
        )
    )
    var fields = input.fields.copy()
    fields.append(field(name, ARROW_INT64, DTypeCode._DT_INT64, False))
    var plan = _plan(fields.copy(), 11)
    plan.partition_by.append(
        WirePartitionByNode(keys.copy(), order_keys^, descending^, exprs^, _child(input.plan.copy()), List[Bool]())
    )
    return Node(plan^, fields^)


def unique(var input: Node, o: Options) raises KomiraError -> Node:
    """One row for each distinct value of the columns `o.subset` (every
    column when None), as `o.keep` says."""
    if o.maintain_order:
        raise unsupported(
            "unique: maintain_order=True keeps rows in input order, and a plan has no row order; sort the result instead"
        )
    var keep = o.keep
    if keep != "any" and keep != "first" and keep != "last" and keep != "none":
        raise invalid("unique: keep must be 'any', 'first', 'last' or 'none', not " + _quoted(keep))
    if keep == "first" or keep == "last":
        raise unsupported(
            "unique: keep=" + _quoted(keep) + " picks a row by row order, which a plan does not have; use keep='any'"
        )
    var columns = _names(input.fields)
    var names = keys_of("unique", o.subset.value(), input.fields) if o.subset else columns.copy()
    var base: Node
    if input.plan._oneof0_case == 6:
        # A sort's order is lost: the rows are picked from its input.
        base = Node(input.plan.sort[0].child[0].copy(), input.fields.copy())
    else:
        base = input^
    var every = len(names) == len(columns)
    if keep == "any" and every:
        var plan = _plan(base.fields.copy(), 8)
        plan.distinct.append(WireDistinctNode(False, List[String](), _child(base.plan.copy()), False, 0))
        return Node(plan^, base.fields.copy())
    var taken = columns.copy()
    var windowed: Node
    var win: String
    if keep == "any":
        win = _slot("__komira_win", 0, taken)
        windowed = _window(base^, names, WindowFn.PF_ROW_NUMBER, "", win, Optional(names[0]))
    else:
        var arg = _slot("__komira_arg", 0, taken)
        win = _slot("__komira_win", 1, taken)
        var counted = List[Expr]()
        counted.append(lit(1).alias(arg))
        windowed = _window(with_columns(base^, counted), names, WindowFn.PF_COUNT, arg, win, None)
    var kept = List[Expr]()
    kept.append(col(win) == 1)
    var rows = filter(windowed^, kept)
    var items = List[Typed]()
    for f in rows.fields:
        if _has(columns, f.name):
            items.append(Typed(col_ref(f.name), f.copy()))
    return _project(rows^, items^)


def build(var source: WireParquetSource, verbs: List[Verb]) raises KomiraError -> Node:
    """The plan of `verbs` over the scan of `source`."""
    return build_on(scan(source^), verbs)


def build_on(var node: Node, verbs: List[Verb]) raises KomiraError -> Node:
    """The plan of `verbs` over `node`, a scan."""
    for v in verbs:
        if v.kind == FILTER:
            node = filter(node^, v.exprs)
        elif v.kind == SELECT:
            node = select(node^, v.exprs)
        elif v.kind == WITH_COLUMNS:
            node = with_columns(node^, v.exprs)
        elif v.kind == AGG:
            node = aggregate(node^, v.keys, v.exprs)
        elif v.kind == SORT:
            node = sort(node^, v.keys, v.descending, v.nulls_last)
        elif v.kind == UNIQUE:
            node = unique(node^, v.options)
        elif v.kind == DROP_NULLS:
            node = drop_nulls(node^, v.options.subset)
        else:
            node = head(node^, v.n)
    return node^
