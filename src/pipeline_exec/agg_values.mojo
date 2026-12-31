# =============================================================================
# agg_values -- the values MEDIAN and QUANTILE_CONT keep
# =============================================================================
#
# MEDIAN(x) is DuckDB's quantile_cont(x, 0.5), and QUANTILE_CONT(x, q) the
# value at the fraction q of the sorted non-NULL values of x, interpolated.
# Neither folds into a fixed cell: the three aggregation sinks keep every
# non-NULL value of such an aggregate beside their cells, here, and answer
# when the workers' values are merged.
#
# A worker's state is a `ValueSlot`: per aggregate, the worker group index and
# the value of every non-NULL row it folded, in two lists side by side. A
# value is kept as a double: a FLOAT64 as it is, a signed or unsigned
# integer converted, which is the double DuckDB interpolates (it sorts the integers and converts
# the two it picks; the conversion keeps their order, so the two picked are
# the same values). A DECIMAL128 or a FLOAT32 (DuckDB's answer keeps the
# input's type there, not the DOUBLE the plan declares) and any type that is
# not a signed or unsigned integer or a FLOAT64 are refused by
# `agg_fold.bind_column`, by name. The cell of the aggregate (`agg_fold`)
# still takes the column's type and counts the values, so a group with none is
# NULL as for any other aggregate.
#
# `combine` (`ValueMerge`) runs once after the workers joined. Each worker's
# values move under the merged group index of their worker group (the
# caller's `group_map`), and the worker's lists are freed. `finish` then sorts
# each group's values and writes the answer into the merged cell's `fvalue`:
#
#   n values, RN = (n - 1) * q, FRN = floor(RN), CRN = ceil(RN)
#   FRN == CRN   the value at FRN
#   otherwise    lo * (1 - d) + hi * d, lo and hi the values at FRN and CRN,
#                d = RN - FRN
#
# which is DuckDB's continuous interpolation, and is the mean of the two middle
# values for MEDIAN of an even count. The order is DuckDB's order of floats:
# NaN is above every other value, +inf included, and is counted, so a group
# whose upper half is NaN answers NaN.
#
# A QUANTILE_CONT whose third argument names one of polars' other
# interpolation methods (the dataframe frontends send it; SQL never does)
# answers by that method from the same sorted values and the same RN, FRN and
# CRN:
#
#   nearest    the value at RN rounded half away from zero (FRN + 1 when
#              RN - FRN >= 0.5, else FRN), as polars rounds it
#   lower      the value at FRN
#   higher     the value at CRN
#   midpoint   the value at FRN when FRN == CRN, else (lo + hi) / 2
#
# With no third argument it is linear, the interpolation above.
#
# Memory is charged before it is used: 16 bytes a value to the worker's
# reservation as it is kept (the sink returns it once the worker is merged),
# 16 bytes a value to the merge's own reservation as it is moved, and 8 bytes
# a value more while `finish` sorts the values by group. A denial fails the
# query by name. The grouped sink with such an aggregate does not spill: its
# values are kept apart from the group table it would write.

from std.math import (
    ceil,
    floor,
    nan,
)

from arrow.arrow_types import ArrowType
from arrow.schema import RecordBatch
from plan_expr.agg_expr import (
    AGG_COUNT,
    AGG_MEDIAN,
    AGG_QUANTILE_CONT,
    AggExpr,
)

from .agg_fold import (
    AggCell,
    unfused_product,
    IN_FLOAT,
    SERVED_AGGREGATES,
    WideColumn,
    keeps_values,
    sink_serves,
)
from .segment_pool import (
    MEMORY_BUDGET_EXCEEDED,
    SegmentPool,
    WorkerReservation,
)

comptime VALUE_BYTES = 16
"""The bytes a kept value is charged: its group index and its double."""

comptime QUANTILE_LINEAR: UInt8 = 0
"""A QUANTILE_CONT with no third argument, and MEDIAN: DuckDB's continuous
interpolation."""
comptime QUANTILE_NEAREST: UInt8 = 1
"""polars' "nearest": the value at (n - 1) * q rounded half away from zero."""
comptime QUANTILE_LOWER: UInt8 = 2
"""polars' "lower": the value at the floor of (n - 1) * q."""
comptime QUANTILE_HIGHER: UInt8 = 3
"""polars' "higher": the value at the ceiling of (n - 1) * q."""
comptime QUANTILE_MIDPOINT: UInt8 = 4
"""polars' "midpoint": the mean of the values at the floor and the ceiling."""

comptime QUANTILE_METHODS = (
    '"nearest", "lower", "higher" or "midpoint" (linear has none)'
)
"""The names a QUANTILE_CONT's third argument may hold, as a refusal names
them."""


def quantile_method_of(name: String) -> Int:
    """The method a QUANTILE_CONT's third argument names, as one of the
    `QUANTILE_*` codes; -1 for a name that is none of them."""
    if name == "nearest":
        return Int(QUANTILE_NEAREST)
    if name == "lower":
        return Int(QUANTILE_LOWER)
    if name == "higher":
        return Int(QUANTILE_HIGHER)
    if name == "midpoint":
        return Int(QUANTILE_MIDPOINT)
    return -1


def check_quantile_method(
    ref agg: AggExpr, ref where_: String, ref label: String
) raises -> UInt8:
    """The interpolation method of an aggregate `check_agg_args` admitted:
    for a QUANTILE_CONT with a third argument, the method it names, which
    must be a string constant of `QUANTILE_METHODS` (refused by name
    otherwise); `QUANTILE_LINEAR` for a QUANTILE_CONT with none and for every
    other aggregate."""
    if agg.func != AGG_QUANTILE_CONT or not agg.child2:
        return QUANTILE_LINEAR
    ref method = agg.child2.value()
    if method.is_literal() and method.literal_value().is_string():
        var code = quantile_method_of(method.literal_value().string_val)
        if code >= 0:
            return UInt8(code)
    raise Error(
        where_
        + ": "
        + label
        + " takes its interpolation method as a constant string: "
        + QUANTILE_METHODS
    )


def values_denied(
    ref where_: String, bytes: Int, ref pool: SegmentPool
) -> Error:
    """The refusal of a sink whose MEDIAN or QUANTILE_CONT values the pool
    denied."""
    return Error(
        String(MEMORY_BUDGET_EXCEEDED)
        + ": "
        + where_
        + " was denied "
        + String(bytes)
        + " bytes of the segment's memory pool for its MEDIAN and"
        " QUANTILE_CONT values (budget "
        + String(pool.budget())
        + ", granted "
        + String(pool.granted())
        + ")"
    )


def check_agg_args(
    ref agg: AggExpr, ref where_: String, ref label: String
) raises -> Float64:
    """Refuse by name, when a sink is built, an aggregate the sinks do not
    serve or one without the arguments it takes. The fraction of a MEDIAN
    (0.5) or a QUANTILE_CONT (its second argument, a FLOAT64 constant in
    [0, 1]); 0.0 for any other aggregate. A QUANTILE_CONT may have a third
    argument, its interpolation method (`check_quantile_method` reads it),
    and has no fourth."""
    var func = agg.func
    if not sink_serves(func):
        raise Error(
            where_
            + " does not serve aggregate tag "
            + String(Int(func))
            + " ("
            + SERVED_AGGREGATES
            + ")"
        )
    if func == AGG_QUANTILE_CONT:
        # By field: `num_children` stops at the first empty slot, so it would
        # not see a fourth argument behind an empty third.
        if not agg.child or not agg.child1 or agg.child3:
            raise Error(
                where_
                + ": "
                + label
                + " takes two arguments, a value and a constant fraction,"
                " and a third, its interpolation method, for any but linear"
            )
        ref fraction = agg.child1.value()
        if not fraction.is_literal():
            raise Error(
                where_ + ": " + label + " takes a constant fraction, not an"
                " expression"
            )
        var v = fraction.literal_value()
        if not v.is_float():
            raise Error(
                where_ + ": " + label + " takes a FLOAT64 constant fraction"
            )
        var q = v.float_val
        if not (q >= 0.0 and q <= 1.0):
            raise Error(
                where_
                + ": "
                + label
                + ": QUANTILE can only take parameters in the range [0, 1]"
            )
        return q
    if agg.num_children() > 1:
        raise Error(where_ + ": " + label + " takes one argument")
    if not agg.child and func != AGG_COUNT:
        raise Error(where_ + ": " + label + " has no argument")
    if func == AGG_MEDIAN:
        return 0.5
    return 0.0


struct ValueSlot(Movable):
    """The kept values of a worker (or of the merge): per aggregate, the group
    index and the value of each, side by side."""

    var groups: List[List[Int]]
    var values: List[List[Float64]]

    def __init__(out self, n_aggs: Int):
        self.groups = List[List[Int]](capacity=n_aggs)
        self.values = List[List[Float64]](capacity=n_aggs)
        for _ in range(n_aggs):
            self.groups.append(List[Int]())
            self.values.append(List[Float64]())

    def count(self, agg: Int) -> Int:
        """The values kept for aggregate `agg`."""
        return len(self.values[agg])


def reserve_values(
    mut reservation: WorkerReservation,
    n: Int,
    ref where_: String,
    ref pool: SegmentPool,
) raises:
    """Charge `n` values to `reservation`, or fail the query by name."""
    var bytes = n * VALUE_BYTES
    if not reservation.try_grow(bytes):
        raise values_denied(where_, bytes, pool)


@always_inline
def keep_value(mut slot: ValueSlot, agg: Int, group: Int, value: Float64):
    """Keep `value` of group `group` for aggregate `agg`; charged by the
    caller."""
    slot.groups[agg].append(group)
    slot.values[agg].append(value)


def reserve_wide(
    mut reservation: WorkerReservation,
    ref w: WideColumn,
    rows: Int,
    ref where_: String,
    ref pool: SegmentPool,
) raises:
    """Charge the non-NULL values of the first `rows` rows of `w`."""
    var n = rows
    if len(w.valid) > 0:
        n = 0
        for r in range(rows):
            if w.valid[r]:
                n += 1
    reserve_values(reservation, n, where_, pool)


def keep_wide(mut slot: ValueSlot, agg: Int, group: Int, ref w: WideColumn, row: Int):
    """Keep row `row` of `w` under group `group` unless it is NULL; charged
    by the caller (`reserve_wide`)."""
    if len(w.valid) > 0 and not w.valid[row]:
        return
    if w.bind.kind == IN_FLOAT:
        keep_value(slot, agg, group, w.fvals[row])
    else:
        keep_value(slot, agg, group, w.vals[row].cast[DType.float64]())


def keep_column[
    dtype: DType
](
    mut slot: ValueSlot,
    agg: Int,
    group: Int,
    ref batch: RecordBatch,
    col_idx: Int,
    rows: Int,
) raises:
    """Keep the non-NULL values of the first `rows` rows of column `col_idx`
    of `batch`, a column of `dtype`, under group `group`."""
    ref col = batch.column_at(col_idx)
    var arr = col.as_primitive[dtype]()
    var has_nulls = col.null_count() > 0
    for r in range(rows):
        if has_nulls and arr.is_null(r):
            continue
        keep_value(slot, agg, group, arr.get(r).cast[DType.float64]())


def keep_column_values(
    mut slot: ValueSlot,
    agg: Int,
    group: Int,
    ref batch: RecordBatch,
    col_idx: Int,
    rows: Int,
    mut reservation: WorkerReservation,
    ref where_: String,
    ref pool: SegmentPool,
) raises:
    """Charge and keep the non-NULL values of column `col_idx` (`rows` rows)
    under group `group`. The column was bound by `agg_fold.fold_column`, which
    refused any type but an integer and FLOAT64."""
    ref col = batch.column_at(col_idx)
    reserve_values(reservation, rows - col.null_count(), where_, pool)
    var at = col.arrow_type
    if at == ArrowType.FLOAT64:
        keep_column[DType.float64](slot, agg, group, batch, col_idx, rows)
    elif at == ArrowType.INT64:
        keep_column[DType.int64](slot, agg, group, batch, col_idx, rows)
    elif at == ArrowType.INT8:
        keep_column[DType.int8](slot, agg, group, batch, col_idx, rows)
    elif at == ArrowType.INT16:
        keep_column[DType.int16](slot, agg, group, batch, col_idx, rows)
    elif at == ArrowType.UINT8:
        keep_column[DType.uint8](slot, agg, group, batch, col_idx, rows)
    elif at == ArrowType.UINT16:
        keep_column[DType.uint16](slot, agg, group, batch, col_idx, rows)
    elif at == ArrowType.UINT32:
        keep_column[DType.uint32](slot, agg, group, batch, col_idx, rows)
    elif at == ArrowType.UINT64:
        keep_column[DType.uint64](slot, agg, group, batch, col_idx, rows)
    else:
        keep_column[DType.int32](slot, agg, group, batch, col_idx, rows)


def _value_at(ref sorted: List[Float64], i: Int) -> Float64:
    """The value at index `i` of the values in DuckDB's order of floats:
    `sorted` holds the values that are not NaN, sorted, and every index past
    them is a NaN."""
    if i < len(sorted):
        return sorted[i]
    return nan[DType.float64]()


def _float_order(ref values: List[Float64]) -> List[Float64]:
    """The values of `values` that are not NaN, sorted: with `_value_at`,
    DuckDB's order of floats."""
    var sorted = List[Float64](capacity=len(values))
    for i in range(len(values)):
        if values[i] == values[i]:
            sorted.append(values[i])
    sort(sorted)
    return sorted^


def quantile_cont(var values: List[Float64], q: Float64) -> Float64:
    """DuckDB's quantile_cont of `values` (not empty) at the fraction `q`, in
    [0, 1]."""
    var n = len(values)
    var sorted = _float_order(values)
    var rn = Float64(n - 1) * q
    var frn = floor(rn)
    var crn = ceil(rn)
    var lo = _value_at(sorted, Int(frn))
    if frn == crn:
        return lo
    var hi = _value_at(sorted, Int(crn))
    var d = rn - frn
    # Each product rounded on its own, as DuckDB's build rounds them.
    return unfused_product(lo, 1.0 - d) + unfused_product(hi, d)


def quantile_pick(var values: List[Float64], q: Float64, method: UInt8) -> Float64:
    """The quantile of `values` (not empty) at the fraction `q`, in [0, 1],
    by `method`, one of the `QUANTILE_*` codes: `QUANTILE_LINEAR` is
    `quantile_cont`, and the others polars' methods of that name."""
    if method == QUANTILE_LINEAR:
        return quantile_cont(values^, q)
    var n = len(values)
    var sorted = _float_order(values)
    var rn = Float64(n - 1) * q
    var frn = floor(rn)
    var crn = ceil(rn)
    if method == QUANTILE_NEAREST:
        # Half away from zero, Rust's f64::round, which polars applies; RN is
        # never negative, and RN - FRN is exact.
        var at = frn + 1.0 if rn - frn >= 0.5 else frn
        return _value_at(sorted, Int(at))
    if method == QUANTILE_LOWER:
        return _value_at(sorted, Int(frn))
    if method == QUANTILE_HIGHER:
        return _value_at(sorted, Int(crn))
    var lo = _value_at(sorted, Int(frn))
    if frn == crn:
        return lo
    return (lo + _value_at(sorted, Int(crn))) / 2.0


struct ValueMerge(Movable):
    """The values of every worker, under the merged groups."""

    var slot: ValueSlot
    var reservation: WorkerReservation

    def __init__(out self, n_aggs: Int, var reservation: WorkerReservation):
        self.slot = ValueSlot(n_aggs)
        self.reservation = reservation^

    def merge_worker(
        mut self,
        mut worker: ValueSlot,
        ref group_map: List[Int],
        ref where_: String,
        ref pool: SegmentPool,
    ) raises:
        """Move the values of `worker` under the merged group of their worker
        group (`group_map`); the worker's lists are emptied."""
        for agg in range(len(worker.values)):
            var n = worker.count(agg)
            if n == 0:
                continue
            reserve_values(self.reservation, n, where_, pool)
            ref groups = worker.groups[agg]
            ref values = worker.values[agg]
            for k in range(n):
                keep_value(self.slot, agg, group_map[groups[k]], values[k])
            worker.groups[agg] = List[Int]()
            worker.values[agg] = List[Float64]()

    def finish(
        mut self,
        mut cells: List[AggCell],
        ref funcs: List[UInt8],
        ref fractions: List[Float64],
        ref methods: List[UInt8],
        n_groups: Int,
        ref where_: String,
        ref pool: SegmentPool,
    ) raises:
        """Write the answer of every MEDIAN and QUANTILE_CONT of every group
        into its cell (`cells[g * len(funcs) + agg]`), by the aggregate's
        fraction and interpolation method (`check_quantile_method`), then
        free the values and return their memory."""
        var na = len(funcs)
        for agg in range(na):
            if not keeps_values(funcs[agg]):
                continue
            var n = self.slot.count(agg)
            if n == 0:
                continue
            # The values by group: a count per group, the start of each group,
            # then every value moved to its group's run.
            reserve_values(self.reservation, (n + 1) // 2, where_, pool)
            var starts = List[Int](capacity=n_groups + 1)
            for _ in range(n_groups + 1):
                starts.append(0)
            ref groups = self.slot.groups[agg]
            ref values = self.slot.values[agg]
            for k in range(n):
                starts[groups[k] + 1] += 1
            for g in range(n_groups):
                starts[g + 1] += starts[g]
            var next = starts.copy()
            var by_group = List[Float64](capacity=n)
            for _ in range(n):
                by_group.append(0.0)
            for k in range(n):
                var g = groups[k]
                by_group[next[g]] = values[k]
                next[g] += 1
            self.slot.groups[agg] = List[Int]()
            self.slot.values[agg] = List[Float64]()
            for g in range(n_groups):
                var lo = starts[g]
                var hi = starts[g + 1]
                if lo == hi:
                    continue
                var run = List[Float64](capacity=hi - lo)
                for k in range(lo, hi):
                    run.append(by_group[k])
                ref cell = cells[g * na + agg]
                cell.fvalue = quantile_pick(run^, fractions[agg], methods[agg])
                cell.count = hi - lo
        self.reservation.give_back_all()
