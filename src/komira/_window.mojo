"""The windows of a LazyFrame's row-wise verbs (`select`, `with_columns`,
`filter`): `over`, the aggregates they broadcast, and `rank`, as komira's
Python frames build them (python/komira/pl/_window.py and _scope.py), with
their refusals.

A verb gathers the windows of its expressions into `Windows` and builds:

    PROJECT        the verb's outputs (a FILTER under it for filter), over
    PARTITION BY   one node per window, each appending its column, over
    PROJECT        the frame's columns and the argument columns (when there are any), over
    the frame's plan below its sort

and, on an ordered frame whose sort keys the outputs keep unchanged, the sort
again on top, as a window's rows come out in its partitions' order. The order
of a frame is its sort, kept through a filter, a head and a projection that
keeps its keys (`order_of`).

How each answer is built:
- an aggregate (`sum`, `mean`, `min`, `max`, `count`, `len()`) is the window
  of the partition of the `over(...)` around it, of the whole frame without
  one (a broadcast), with no order: the aggregate of the whole partition. As
  in `group_by(...).agg(...)`, `sum`, `mean`, `min` and `max` are over Int64
  and Float64, and a `sum` is 0 where the window's is NULL;
- `rank` orders by its own value, NULLs last: "min" is RANK, "dense"
  DENSE_RANK, "max" the count of the partition's values that are not NULL
  less the RANK in the other direction, plus 1, and "average" the mean of the
  "min" and "max" ranks (their sum halved, a Float64); "ordinal" is
  ROW_NUMBER ordered by the value and then by the order of the
  `over(order_by=...)` around it, else of the frame's sort; a NULL ranks NULL;
- an argument that is not a column is computed into a column of its own
  first, and windows that are the same are one column.

The engine's window fields: `count`, `rank` and `dense_rank` an Int64 and
`avg` a Float64, never NULL; `sum` an Int64 over an Int64, else a Float64,
never NULL; `min` and `max` their argument's type and nullability.

Refused by name, with Python's message: `over` with no partition key and no
`order_by`, or with a key named twice (ARGUMENT_INVALID); a `mapping_strategy`
other than "group_to_rows", `over` inside `over`, a window inside an aggregate
or in `group_by(...).agg(...)`, a window over another window's result, and
`rank` by "ordinal" with neither order, by "random", with a `seed` or of an
aggregate, and a `median`, `std`, `var` or `quantile` over rows, which no
window function computes (EXPRESSION_UNSUPPORTED); another rank method
(ARGUMENT_INVALID).
"""

from komira_error import EXPRESSION_UNSUPPORTED, KomiraError
from plan_proto.plan import (
    WireExpr,
    WireField,
    WireFrame,
    WirePartitionByNode,
    WirePartitionExpr,
    WirePlan,
    WireSortNode,
)
from plan_proto.plan_vocabulary import AggFn, DTypeCode, FrameBound, FrameUnits, ScalarKind, WindowFn

from ._case import bare
from ._namespaces import _quoted
from ._plan import (
    Node,
    Typed,
    _agg_name,
    _alias,
    _child,
    _find,
    _is_number,
    _plan,
    _project,
    _refuse,
    _renamed,
    _scalar,
    col_ref,
    describe,
    field,
    output_name,
    scalar,
)
from ._statistics import refuse_window
from ._types import ARROW_FLOAT64, ARROW_INT64, invalid, type_name, unsupported
from .expr import Expr, _AGG, _COL, _LEN, _OVER, _RANK, _SLOT, lit, when

comptime _METHODS = "'average', 'min', 'max', 'dense', 'ordinal', 'random'"


@fieldwise_init
struct _Win(Copyable, Movable):
    """One window: `func` of the column `column` ("" for none) over the
    partitions of `keys`, ordered by `order`, each key descending when
    `descending` says and with its NULLs first when `nulls_first` says (empty:
    the engine's default); `field` is its column."""

    var func: Int
    var column: String
    var keys: List[String]
    var order: List[String]
    var descending: List[Bool]
    var nulls_first: List[Bool]
    var field: WireField


def _int64(name: String) -> WireField:
    return field(name, ARROW_INT64, DTypeCode._DT_INT64, False)


def _key(e: Expr) -> String:
    """`e` written out whole, so that two expressions are one column when
    they are the same."""
    var out = String(e._kind) + ":" + String(e._op) + ":" + String(e._text.byte_length()) + ":" + e._text
    out += ":" + String(e._int) + ":" + String(e._float) + (":t(" if e._bool else ":f(")
    for a in e._args:
        out += _key(a) + ","
    return out + ")"


def _reads_window(e: Expr) -> Bool:
    if e._kind == _SLOT:
        return True
    for a in e._args:
        if _reads_window(a):
            return True
    return False


struct Windows(Movable):
    """The columns the expressions of one row-wise verb need beside the
    frame's (Python's `Windows`): `pre`, arguments computed into a column of
    their own over the frame, and `wins`, the windows over the frame and
    `pre`. A gathered column takes a name no column of the frame and no
    output of the verb has. `frame_order` is the frame's sort, and
    `over_order` the `order_by` of the `over` being gathered."""

    var verb: String
    var frame: List[WireField]
    var frame_order: Optional[Order]
    var over_order: Optional[Order]
    var pre: List[Typed]
    var _pre_keys: List[String]
    var wins: List[_Win]
    var _win_keys: List[String]
    var _taken: List[String]

    def __init__(out self, verb: String, frame: List[WireField], outputs: List[String], frame_order: Optional[Order]):
        self.verb = verb
        self.frame = frame.copy()
        self.frame_order = frame_order.copy()
        self.over_order = None
        self.pre = List[Typed]()
        self._pre_keys = List[String]()
        self.wins = List[_Win]()
        self._win_keys = List[String]()
        self._taken = outputs.copy()
        for f in frame:
            self._taken.append(f.name)

    def gathered(self) -> Bool:
        """Whether the verb's expressions hold a window."""
        return len(self.wins) > 0

    def _slot(mut self, base: String) -> String:
        var name = base + "_" + String(len(self.pre) + len(self.wins))
        var free = False
        while not free:
            free = True
            for t in self._taken:
                if t == name:
                    free = False
            if not free:
                name = "_" + name.copy()
        self._taken.append(name)
        return name

    def below(self) -> List[WireField]:
        """The frame's fields, then the argument columns'."""
        var out = self.frame.copy()
        for p in self.pre:
            out.append(p.field.copy())
        return out^

    def fields(self) -> List[WireField]:
        """The fields the verb's outputs are typed over: the frame's, the
        argument columns', then the windows'."""
        var out = self.below()
        for w in self.wins:
            out.append(w.field.copy())
        return out^

    def column(mut self, e: Expr) raises KomiraError -> String:
        """The name of a column holding `e`: a column of the frame, or an
        argument column computed for it."""
        var b = bare(e)
        if _reads_window(b):
            raise unsupported(
                self.verb + ": a window over the result of another window is not supported; "
                + "compute the inner one with with_columns(...) first"
            )
        if b._kind == _COL:
            return b._text
        var key = _key(b)
        for i in range(len(self._pre_keys)):
            if self._pre_keys[i] == key:
                return self.pre[i].field.name
        var t = scalar(b, self.below())
        var name = self._slot("__komira_arg")
        self.pre.append(Typed(t.expr.copy(), _renamed(t.field, name)))
        self._pre_keys.append(key)
        return name

    def window(mut self, func: Int, column: String, keys: List[String], order: String, descending: Bool, typed: WireField) -> String:
        """The name of the column of a window: `func` of `column` over the
        partitions of `keys`, ordered by the column `order` ("" for none);
        `typed` is its field, renamed. Windows that are the same are one
        column."""
        var by = List[String]()
        var down = List[Bool]()
        if order != "":
            by.append(order)
            down.append(descending)
        return self.ordered_window(func, column, keys, by, down, List[Bool](), typed)

    def ordered_window(
        mut self,
        func: Int,
        column: String,
        keys: List[String],
        order: List[String],
        descending: List[Bool],
        nulls_first: List[Bool],
        typed: WireField,
    ) -> String:
        """`window` ordered by the columns `order`, each descending when
        `descending` says and with its NULLs first when `nulls_first` says
        (empty: the engine's default)."""
        var key = String(func) + ":" + column
        for i in range(len(order)):
            key += ":" + String(order[i].byte_length()) + ":" + order[i] + (":d" if descending[i] else ":a")
        for b in nulls_first:
            key += ":f" if b else ":l"
        key += "|"
        for k in keys:
            key += String(k.byte_length()) + ":" + k
        for i in range(len(self._win_keys)):
            if self._win_keys[i] == key:
                return self.wins[i].field.name
        var name = self._slot("__komira_win")
        self.wins.append(
            _Win(func, column, keys.copy(), order.copy(), descending.copy(), nulls_first.copy(), _renamed(typed, name))
        )
        self._win_keys.append(key)
        return name

    def order(self, what: String) raises KomiraError -> Order:
        """The order a window that reads the rows in order reads them in: the
        `order_by` of the `over` around it, else the frame's sort (Python's
        `Scope.order`)."""
        if self.over_order:
            return self.over_order.value().copy()
        if not self.frame_order:
            raise unsupported(
                self.verb + ": " + what + " reads the rows in order, and a plan promises no row order unless it is "
                + "sorted; sort(...) the frame first, or give the order with .over(..., order_by=...)"
            )
        return self.frame_order.value().copy()


def _slot_of(name: String, of: Expr) -> Expr:
    """The column `name`, standing for the expression `of`."""
    var out = Expr(_kind=_SLOT, _text=name)
    out._args.append(of.copy())
    return out^


def _slot_of(of: Expr, value: Expr) -> Expr:
    """`value`, an expression over window columns, standing for `of`."""
    var out = Expr(_kind=_SLOT)
    out._args.append(of.copy())
    out._args.append(value.copy())
    return out^


def first_aggregate(e: Expr) -> Optional[Expr]:
    """The first aggregate `e` holds outside an `over` or a `rank` (Python's
    `_has_agg` says whether there is one), or None."""
    if e._kind == _AGG or e._kind == _LEN:
        return e.copy()
    if e._kind == _OVER or e._kind == _RANK:
        return None
    for a in e._args:
        var found = first_aggregate(a)
        if found:
            return found^
    return None


def broadcasts(e: Expr) -> Bool:
    """Whether `e` reads a column outside an aggregate, or holds a window:
    in a select, its aggregates are then broadcast over the rows."""
    if e._kind == _AGG or e._kind == _LEN:
        return False
    if e._kind == _COL or e._kind == _OVER or e._kind == _RANK:
        return True
    for a in e._args:
        if broadcasts(a):
            return True
    return False


def _check_over(e: Expr) raises KomiraError:
    """The refusals Python's `over` raises when it is called."""
    if e._text != "group_to_rows":
        raise unsupported(
            "over: mapping_strategy=" + _quoted(e._text)
            + " changes the number of rows or gives a list; only mapping_strategy='group_to_rows' is supported"
        )
    if len(e._args) == 1:
        raise invalid("over needs a partition key or an order_by")


def _check_rank(e: Expr) raises KomiraError:
    """The refusals Python's `rank` raises when it is called."""
    var method = e._text
    if method != "average" and method != "min" and method != "max" and method != "dense" and method != "ordinal":
        if method != "random":
            raise invalid("rank: method must be one of " + _METHODS + ", not " + _quoted(method))
        raise unsupported(
            "rank: method='random' breaks ties at random, and a plan has no row order; "
            + "use method='min', 'max', 'dense' or 'average'"
        )
    if e._op != 0:
        raise unsupported("rank: seed= is for method='random', which is not supported")
    if first_aggregate(e._args[0]):
        raise unsupported(
            "rank: '" + output_name(e._args[0]) + "' is already an aggregate; an aggregate of an aggregate is not supported"
        )


def refuse_windows(e: Expr, verb: String, inside: Bool) raises KomiraError:
    """Refuses an `over` or a `rank` in `e` where no window is computed:
    inside an aggregate (or when `inside`), and anywhere in
    `group_by(...).agg(...)`."""
    if e._kind == _OVER or e._kind == _RANK:
        var what: String
        if e._kind == _OVER:
            _check_over(e)
            what = "over()"
        else:
            _check_rank(e)
            what = "rank(method=" + _quoted(e._text) + ")"
        if inside:
            raise unsupported(verb + ": " + what + " is a window inside an aggregate or a sort key, which is not supported")
        raise unsupported(
            verb + ": " + what + " is a window, which is not supported inside group_by().agg(); "
            + "compute it with with_columns(...) first"
        )
    for a in e._args:
        refuse_windows(a, verb, inside or e._kind == _AGG)


def gather(e: Expr, mut w: Windows, keys: List[String], in_over: Bool) raises KomiraError -> Expr:
    """`e` with each window in it gathered into `w` and replaced by what
    reads its column, over the partitions of `keys` (inside an `over` when
    `in_over`). Each column `e` names is checked against the frame's."""
    if e._kind == _COL:
        _ = _find(w.frame, e._text)
        return e.copy()
    if e._kind == _AGG or e._kind == _LEN:
        return _aggregate(e, w, keys)
    if e._kind == _OVER:
        return _over(e, w, in_over)
    if e._kind == _RANK:
        return _rank(e, w, keys, in_over)
    var out = e.copy()
    for i in range(len(e._args)):
        out._args[i] = gather(e._args[i], w, keys, in_over)
    return out^


def _aggregate(e: Expr, mut w: Windows, keys: List[String]) raises KomiraError -> Expr:
    """The aggregate `e` as a window over the partitions of `keys`."""
    if e._kind == _LEN:
        return _slot_of(w.window(WindowFn.PF_COUNT, w.column(lit(1)), keys, "", False, _int64("")), e)
    refuse_window(e, w.verb)
    var arg = e._args[0].copy()
    refuse_windows(arg, w.verb, True)
    var t = scalar(arg, w.frame)
    var op = e._op
    if op != AggFn.AGG_COUNT and not _is_number(t.field):
        raise _refuse(
            EXPRESSION_UNSUPPORTED,
            describe(e) + ": " + _agg_name(op) + " is over Int64 and Float64 columns, not " + type_name(t.field),
        )
    var column = w.column(arg)
    var integer = t.field.arrow_type_id == ARROW_INT64
    if op == AggFn.AGG_COUNT:
        return _slot_of(w.window(WindowFn.PF_COUNT, column, keys, "", False, _int64("")), e)
    if op == AggFn.AGG_MEAN:
        var out = field("", ARROW_FLOAT64, DTypeCode._DT_FLOAT64, False)
        return _slot_of(w.window(WindowFn.PF_AVG, column, keys, "", False, out), e)
    if op == AggFn.AGG_SUM:
        var out = _int64("") if integer else field("", ARROW_FLOAT64, DTypeCode._DT_FLOAT64, False)
        var total = _slot_of(w.window(WindowFn.PF_SUM, column, keys, "", False, out), e)
        # polars' sum of no values is 0; the window's is NULL.
        return _slot_of(e, total.fill_null(0) if integer else total.fill_null(0.0))
    var func = WindowFn.PF_MIN if op == AggFn.AGG_MIN else WindowFn.PF_MAX
    var out = field("", t.field.arrow_type_id, Int(t.field.arrow_type_id), t.field.nullable)
    return _slot_of(w.window(func, column, keys, "", False, out), e)


def _over(e: Expr, mut w: Windows, in_over: Bool) raises KomiraError -> Expr:
    """The expression of `over` `e`, its windows over its partitions."""
    _check_over(e)
    var count = Int(e._int)
    var keys = List[String]()
    for i in range(count):
        var name = e._args[1 + i]._text
        _ = _find(w.frame, name)
        for k in keys:
            if k == name:
                raise invalid("over: a partition key is named more than once")
        keys.append(name)
    var order = List[String]()
    for i in range(1 + count, len(e._args)):
        _ = _find(w.frame, e._args[i]._text)
        order.append(e._args[i]._text)
    if in_over:
        raise unsupported(w.verb + ": over() inside over() is not supported")
    if len(order) > 0:
        var down = List[Bool]()
        var first = List[Bool]()
        for _ in range(len(order)):
            down.append(e._bool)
            first.append(e._op == 0)
        w.over_order = Order(order^, down^, first^)
    var out = gather(e._args[0], w, keys, True)
    w.over_order = None
    return _slot_of(e, out)


def _ranked(mut w: Windows, e: Expr, func: Int, keys: List[String], key: String, descending: Bool) -> Expr:
    return _slot_of(w.window(func, "", keys, key, descending, _int64("")), e)


def _rank(e: Expr, mut w: Windows, keys: List[String], in_over: Bool) raises KomiraError -> Expr:
    """The `rank` `e` over the partitions of `keys`."""
    _check_rank(e)
    var arg = gather(e._args[0], w, keys, in_over)
    var key = w.column(arg)
    var down = e._bool
    var method = e._text
    var value: Expr
    if method == "ordinal":
        # Ties go in the order the rows are read in.
        var order = w.order("rank(method=" + _quoted(method) + ")")
        var by = List[String]()
        var directions = List[Bool]()
        var first = List[Bool]()
        by.append(key)
        directions.append(down)
        first.append(False)
        for i in range(len(order.keys)):
            by.append(order.keys[i])
            directions.append(order.descending[i])
            first.append(order.nulls_first[i])
        value = _slot_of(w.ordered_window(WindowFn.PF_ROW_NUMBER, "", keys, by, directions, first, _int64("")), e)
    elif method == "min":
        value = _ranked(w, e, WindowFn.PF_RANK, keys, key, down)
    elif method == "dense":
        value = _ranked(w, e, WindowFn.PF_DENSE_RANK, keys, key, down)
    else:
        var count = _slot_of(w.window(WindowFn.PF_COUNT, key, keys, "", False, _int64("")), e)
        # The rank of the last of the tied values: the values not after them,
        # the count less those after them.
        var top = count - _ranked(w, e, WindowFn.PF_RANK, keys, key, not down) + 1
        if method == "max":
            value = top^
        else:
            value = (_ranked(w, e, WindowFn.PF_RANK, keys, key, down) + top).cast("float64") * 0.5
    return _slot_of(e, when(arg.is_null()).then(None).otherwise(value))


def slot_typed(e: Expr, fields: List[WireField]) raises KomiraError -> Typed:
    """The `_SLOT` `e` over the columns `fields`: the expression that gives
    its value, or the column it names."""
    if len(e._args) > 1:
        return scalar(e._args[1], fields)
    return Typed(col_ref(e._text), _find(fields, e._text))


# --- the plan ------------------------------------------------------------------


def partition_by(
    var input: Node,
    keys: List[String],
    order: List[String],
    descending: List[Bool],
    nulls_first: List[Bool],
    func: Int,
    column: String,
    appended: WireField,
) -> Node:
    """`input` with the column `appended`: the window `func` of `column`
    ("" for none) over the partitions of `keys`, ordered by `order` with
    `descending` and `nulls_first` (its frame the rows up to the current one
    and its peers) or unordered (its frame the whole partition)."""
    var frame: WireFrame
    if len(order) > 0:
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
            Optional(frame^), appended.name,
        )
    )
    var fields = input.fields.copy()
    fields.append(appended.copy())
    var plan = _plan(fields.copy(), 11)
    plan.partition_by.append(
        WirePartitionByNode(keys.copy(), order.copy(), descending.copy(), exprs^, _child(input.plan.copy()), nulls_first.copy())
    )
    return Node(plan^, fields^)


def windowed(var input: Node, w: Windows) -> Node:
    """`input` below its sort, with the argument columns, then the windows,
    of `w` appended."""
    var node: Node
    if input.plan._oneof0_case == 6:
        node = Node(input.plan.sort[0].child[0].copy(), input.fields.copy())
    else:
        node = input^
    if len(w.pre) > 0:
        var items = List[Typed]()
        for f in node.fields:
            items.append(Typed(col_ref(f.name), f.copy()))
        for p in w.pre:
            items.append(Typed(_alias(p.expr.copy(), p.field.name), p.field.copy()))
        node = _project(node^, items^)
    for win in w.wins:
        node = partition_by(node^, win.keys, win.order, win.descending, win.nulls_first, win.func, win.column, win.field)
    return node^


@fieldwise_init
struct Order(Copyable, Movable):
    """A frame's sort keys, each descending or not and with its NULLs first
    or not."""

    var keys: List[String]
    var descending: List[Bool]
    var nulls_first: List[Bool]


def _carried(order: Order, exprs: List[WireExpr], fields: List[WireField]) -> Optional[Order]:
    """The keys of `order` as the names of the outputs (`exprs`, named by
    `fields`) that are each key's column itself, or None when a key has no
    such output."""
    var keys = List[String]()
    for k in order.keys:
        var found = False
        for i in range(len(exprs)):
            var x = exprs[i].copy()
            if x._oneof0_case == 6:
                var under = x.alias_[0].child[0].copy()
                x = under^
            if not found and x._oneof0_case == 1 and x.col_ref.value().name == k:
                keys.append(fields[i].name)
                found = True
        if not found:
            return None
    return Order(keys^, order.descending.copy(), order.nulls_first.copy())


def order_of(plan: WirePlan) -> Optional[Order]:
    """The order of the rows of `plan`: its sort's, kept through a filter, a
    limit and a projection that keeps the sort's keys; None for no order."""
    var arm = plan._oneof0_case
    if arm == 6:
        var s = plan.sort[0].copy()
        return Order(s.keys.copy(), s.descending.copy(), s.nulls_first.copy())
    if arm == 2:
        return order_of(plan.filter[0].child[0])
    if arm == 7:
        return order_of(plan.limit[0].child[0])
    if arm != 3:
        return None
    var below = order_of(plan.project[0].child[0])
    if not below:
        return None
    return _carried(below.value(), plan.project[0].exprs, plan.output_schema.value().fields)


def resorted(var node: Node, order: Optional[Order]) -> Node:
    """`node`, the Project of a verb over its windows, sorted again by
    `order` (the order of the verb's input) when its outputs keep every key;
    as it is otherwise."""
    if not order:
        return node^
    var kept = _carried(order.value(), node.plan.project[0].exprs, node.fields)
    if not kept:
        return node^
    var k = kept.value().copy()
    var plan = _plan(node.fields.copy(), 6)
    plan.sort.append(WireSortNode(k.keys.copy(), k.descending.copy(), k.nulls_first.copy(), _child(node.plan.copy())))
    return Node(plan^, node.fields.copy())
