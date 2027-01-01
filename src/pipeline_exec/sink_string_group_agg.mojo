# =============================================================================
# sink_string_group_agg -- (SINK_AGG, KEY_DTYPE_STRING, DICT_ENCODED | COLUMNAR)
#                          and (SINK_AGG, KEY_DTYPE_COMPOSITE, COLUMNAR)
# =============================================================================
#
# The grouped aggregation sink over string keys: GROUP BY one or more STRING
# columns, with SUM, COUNT, COUNT(*), COUNT(DISTINCT), MIN, MAX, AVG,
# STDDEV_SAMP, STDDEV_POP, VAR_SAMP, VAR_POP, MEDIAN and QUANTILE_CONT exactly
# as the fixed-width sink (`sink_group_agg`) serves them (with no aggregate, one
# row per distinct key: SELECT DISTINCT): the same `GroupTable`, the same exact
# folds (`agg_fold`), the same merge rule, the same refusals and the same
# charging of the segment pool, float arguments and the fold by source
# position of an ORDER_ROW_RANGE segment (`by_position`, `group_positions`)
# included. What differs is the key.
#
# A worker keeps an `InternTable` (`string_keys`) beside its `GroupTable`: each
# distinct key string is stored once with its content hash, and the group table
# is keyed by the string's id in that table, one 64-bit cell per key column. A
# group's hash is a mix of the content hashes of its key strings, so it is the
# same in every worker. The two rows differ in how a dictionary column reaches
# the intern table:
#
#   DICT_ENCODED   a dictionary column is interned by code: a code is hashed,
#                  probed and byte compared once per morsel however many rows
#                  carry it.
#   COLUMNAR       every row's string is hashed and interned, whatever the
#                  column's encoding.
#
# Either row accepts a flat STRING column, which is interned per row, so a
# Parquet chunk that fell back to plain encoding gives the answer a dictionary
# chunk does. The planner picks DICT_ENCODED only when it can prove every row
# group of the scan is dictionary encoded; the sink does not need that proof
# for correctness, only for speed.
#
# A group exists when a selected row reached it. The sink's groups are the
# rows of its `GroupTable`; its intern table only names their strings. A
# string no selected row used is never interned (the sink interns a dictionary
# code on first use, not the whole dictionary), and was it interned it would
# still be no group.
#
# NULL is a key of its own (a flag, no id) and the empty string is a string:
# they are two groups.
#
# The COMPOSITE row is this sink with `composite=True`: a key of several
# columns whose types differ, or whose strings are not all dictionary encoded
# (GROUP BY an integer, a string and a date). A STRING key column is interned
# as above and takes one cell; any other key column takes the cells of the
# fixed-width row that keys its type (`group_keys.fixed_key_dtype`: one cell
# for an integer, float, date or bool, two for a decimal), with the NULL rule,
# the float canonical forms and the decimal scale rule of that row. The cells
# lie column by column in one row of the `GroupTable`, `_cell_at[k]` being the
# first cell of key column `k`. A group's hash mixes, in column order, the
# content hash of each string column and each cell of each fixed-width column
# (a NULL column contributing `NULL_KEY_HASH` per cell), so it is a function of
# the key's values alone and the same in every worker. The merge remaps the
# string cells to merge ids and copies the fixed-width cells as they are. A
# fixed-width key column must arrive in the type the output declares for it.
#
# `combine` merges the workers' groups in worker order by VALUE. A worker's
# group holds ids of that worker's table, which mean nothing to another; the
# merge interns each such string (its carried hash and its bytes) into a merge
# table of its own, gets a merge id, and probes the merged `GroupTable` with
# the group's hash and the merge ids. The same string met as id 3 in one worker
# and 9 in another is one entry in the merge table and so one merged group. No
# string is re-hashed. The merge is serial, like slice 5's (D8's partitioned
# merge is slice 5b).
#
# Memory is charged to the segment pool before it is used (`group_table`,
# `string_keys`): each worker's group table and intern table to the worker's
# reservation, the merge's two tables to the sink's own. A denial fails the
# query by name. A worker's tables are freed and its reservation returned as
# soon as it is merged, and every reservation is returned when the sink is
# dropped, whether or not the query succeeded.
#
# A dictionary's code-to-id array (4 bytes a dictionary entry, per key column
# read) and `combine`'s worker-to-merge id array (4 bytes an entry of the
# worker) are drawn from the pool before they are made and given back after.
#
# Memory the pool does not see: the buffers of the morsel being folded (per
# key column 17 bytes a row, per aggregate argument 16 bytes and a flag a row,
# the projected batch, a flat STRING key column copied once), freed when
# `consume` returns; the old arrays of a table while it doubles; and the
# output batch.
#
# The order of the output groups is the order the merge first met them (worker
# order, then each worker's first-seen order) and is not specified: a plan that
# needs an order sorts.
#
# Refused when the sink is built: no group-by expression, an aggregate the sink
# does not serve, an aggregate without its argument, an output schema that does
# not list the keys and aggregates, and, for the STRING rows, a declared key
# column that is not STRING (a fixed-width column beside a string key is the
# COMPOSITE row's). Refused when rows arrive: a key
# column that is neither STRING nor a string DICTIONARY, a dictionary code
# outside its dictionary. Under `composite=True`: a declared key column of a
# type no row keys (a timestamp, a binary, ...), and a fixed-width key column
# whose rows arrive in another type than the declared one (or, for a decimal,
# at another scale or a wider precision).

from std.builtin.swap import swap
from std.memory import ArcPointer

from arrow.arrow_types import ArrowType
from arrow.schema import RecordBatch, RecordBatchBuilder, Schema
from column_kernels.compiler_helpers import (
    empty_batch_like_schema,
    materialize_selection_if_present,
)
from morsel.morsel import Morsel
from morsel.morsel_sink import MorselSinkImpl
from morsel.pipeline_execution import PipelineExecution
from operator_api.map_op import MapOp
from physical_plan.physical_plan import AggSinkData, KEY_DTYPE_NONE
from plan_expr.agg_expr import AGG_COUNT_DISTINCT
from plan_expr.expr_id import ExprId
from plan_expr.expr_pool import ExprPool

from .agg_fold import (
    WideColumn,
    agg_name,
    fold_wide,
    keeps_values,
    merge_cell,
    widen_column,
)
from .agg_values import (
    ValueMerge,
    ValueSlot,
    check_agg_args,
    check_quantile_method,
    keep_wide,
    reserve_wide,
)
from .agg_output import agg_result_column_rows, check_declared_type
from .count_distinct import (
    DistinctColumn,
    DistinctMerge,
    DistinctSlot,
    admit_distinct,
    read_distinct_column,
)
from .group_keys import (
    KeyColumn,
    fixed_key_dtype,
    key_output_column,
    key_width,
    read_key_column,
)
from .group_positions import GroupPositions, merge_positions
from .group_table import GroupTable, MAX_GROUP_CAPACITY, mix64
from .segment_pool import MEMORY_BUDGET_EXCEEDED, SegmentPool, WorkerReservation
from .string_keys import (
    InternTable,
    MAX_INTERN_ENTRIES,
    NULL_KEY_HASH,
    STRING_KEY_SEED,
    StrKeyRows,
    read_string_keys,
    string_key_column,
)


struct _StringSlot(Movable):
    var table: GroupTable
    var intern: InternTable
    var map: Optional[MapOp]
    var reservation: WorkerReservation
    var distinct: DistinctSlot
    var values: ValueSlot
    var scratch_cells: List[Int64]
    var scratch_nulls: List[UInt8]
    var started: Bool
    var positions: GroupPositions

    def __init__(
        out self,
        nc: Int,
        na: Int,
        max_groups: Int,
        max_strings: Int,
        var reservation: WorkerReservation,
        var position_reservation: WorkerReservation,
    ):
        self.table = GroupTable(nc, na, max_groups)
        self.positions = GroupPositions(position_reservation^)
        self.intern = InternTable(max_strings)
        self.map = None
        self.reservation = reservation^
        self.distinct = DistinctSlot(na)
        self.values = ValueSlot(na)
        self.scratch_cells = List[Int64]()
        self.scratch_nulls = List[UInt8]()
        for _ in range(nc):
            self.scratch_cells.append(0)
            self.scratch_nulls.append(0)
        self.started = False


struct StringGroupAggSink(MorselSinkImpl):
    """Folds the morsels of a segment into one row of aggregates per group of
    string keys."""

    var _seg_id: Int
    var _where: String
    var _by_code: Bool
    var _nk: Int
    # The key cells of a group: one per STRING key column, the fixed-width
    # row's count per other column (COMPOSITE only); `_cell_at[k]` is the
    # first cell of key column `k`, and `_fixed[k]` the row that reads column
    # `k`, `KEY_DTYPE_NONE` for a STRING column.
    var _nc: Int
    var _cell_at: List[Int]
    var _fixed: List[UInt8]
    var _max_groups: Int
    var _max_strings: Int
    var _funcs: List[UInt8]
    # The fraction of each MEDIAN or QUANTILE_CONT (0.0 for the others).
    var _fractions: List[Float64]
    # The interpolation method of each QUANTILE_CONT (`QUANTILE_LINEAR` for
    # the others).
    var _methods: List[UInt8]
    var _arg_col: List[Int]
    var _labels: List[String]
    var _key_labels: List[String]
    var _schema: Schema
    var _exprs: ArcPointer[ExprPool]
    var _expr_ids: List[ExprId]
    var _names: List[String]
    var _pool: SegmentPool
    # One slot per worker, each behind its own ArcPointer in a List: a slot
    # holds heap (the tables), so it is never kept in a Slab mutated through
    # get_mut_interior. A worker touches only the slot of its own task id.
    var _slots: List[ArcPointer[_StringSlot]]
    var _merge_reservation: WorkerReservation
    var _merge_intern: InternTable
    var _merged: GroupTable
    var _combined: Bool
    # Fold the float aggregates by source position (ORDER_ROW_RANGE).
    var _by_position: Bool

    def __init__(
        out self,
        ref data: AggSinkData,
        by_code: Bool,
        var pool: SegmentPool,
        seg_id: Int,
        max_groups: Int = MAX_GROUP_CAPACITY,
        max_strings: Int = MAX_INTERN_ENTRIES,
        composite: Bool = False,
        by_position: Bool = False,
    ) raises:
        var where_ = (
            "pipeline_exec: the string-keyed aggregation sink of"
            " segment "
            + String(seg_id)
        )
        if composite:
            where_ = (
                "pipeline_exec: the composite-keyed aggregation sink of"
                " segment "
                + String(seg_id)
            )
        var nk = len(data.group_by_exprs)
        var na = len(data.agg_exprs)
        if nk == 0:
            raise Error(
                where_ + " has no group-by expression; this sink is the keyed"
                " rows"
            )
        if data.output_schema.num_columns() != nk + na:
            raise Error(
                where_
                + " declares "
                + String(data.output_schema.num_columns())
                + " output columns for "
                + String(nk)
                + " keys and "
                + String(na)
                + " aggregates"
            )
        self._seg_id = seg_id
        self._where = where_
        self._by_code = by_code
        self._nk = nk
        self._nc = 0
        self._cell_at = List[Int]()
        self._fixed = List[UInt8]()
        self._max_groups = max_groups
        self._max_strings = max_strings
        self._funcs = List[UInt8]()
        self._fractions = List[Float64]()
        self._methods = List[UInt8]()
        self._arg_col = List[Int]()
        self._labels = List[String]()
        self._key_labels = List[String]()
        self._expr_ids = List[ExprId]()
        self._names = List[String]()
        var expr_pool = ExprPool()
        for k in range(nk):
            var t = data.output_schema.field_arrow_type(k)
            var fixed: UInt8 = KEY_DTYPE_NONE
            if t != ArrowType.STRING:
                if not composite:
                    raise Error(
                        where_
                        + " declares output column "
                        + String(k)
                        + " (a key) as "
                        + String(t)
                        + "; the string rows key STRING columns, and a key"
                        " of another type beside a string key is the"
                        " COMPOSITE row's"
                    )
                fixed = fixed_key_dtype(t)
                if fixed == KEY_DTYPE_NONE:
                    raise Error(
                        where_
                        + " declares output column "
                        + String(k)
                        + " (a key) as "
                        + String(t)
                        + ", which no key row keys"
                    )
            self._cell_at.append(self._nc)
            self._fixed.append(fixed)
            self._nc += 1 if fixed == KEY_DTYPE_NONE else key_width(t)
            self._key_labels.append("group key " + String(k))
            self._names.append("group_key_" + String(k))
            self._expr_ids.append(
                expr_pool.register(data.group_by_exprs[k].copy())
            )
        for i in range(na):
            ref agg = data.agg_exprs[i]
            var func = agg.func
            var label = (
                agg_name(func) + " (output column " + String(nk + i) + ")"
            )
            self._fractions.append(check_agg_args(agg, where_, label))
            self._methods.append(check_quantile_method(agg, where_, label))
            if not agg.child:
                self._arg_col.append(-1)
            else:
                self._arg_col.append(len(self._expr_ids))
                self._names.append("agg_arg_" + String(i))
                self._expr_ids.append(
                    expr_pool.register(agg.child.value().copy())
                )
            check_declared_type(func, data.output_schema, nk + i, label)
            self._funcs.append(func)
            self._labels.append(label^)
        self._schema = data.output_schema.copy()
        self._exprs = ArcPointer[ExprPool](expr_pool^)
        self._pool = pool^
        self._slots = List[ArcPointer[_StringSlot]]()
        self._merge_reservation = WorkerReservation(self._pool.share())
        self._merge_intern = InternTable(max_strings)
        self._merged = GroupTable(self._nc, na, max_groups)
        self._combined = False
        self._by_position = by_position

    def _refused(
        self, too_many: Bool, what: String, denied_bytes: Int
    ) -> Error:
        if too_many:
            return Error(
                self._where
                + " has more "
                + what
                + " than it holds ("
                + String(self._max_groups)
                + " groups, "
                + String(self._max_strings)
                + " distinct strings, or a string over 2 GiB)"
            )
        return Error(
            String(MEMORY_BUDGET_EXCEEDED)
            + ": "
            + self._where
            + " was denied "
            + String(denied_bytes)
            + " bytes of the segment's memory pool for its "
            + what
            + " (budget "
            + String(self._pool.budget())
            + ", granted "
            + String(self._pool.granted())
            + ")"
        )

    def resize_worker_state(mut self, num_workers: Int) -> None:
        self._slots = List[ArcPointer[_StringSlot]](capacity=num_workers)
        for _ in range(num_workers):
            self._slots.append(
                ArcPointer[_StringSlot](
                    _StringSlot(
                        self._nc,
                        len(self._funcs),
                        self._max_groups,
                        self._max_strings,
                        WorkerReservation(self._pool.share()),
                        WorkerReservation(self._pool.share()),
                    )
                )
            )

    def consume(self, worker_id: Int, var morsel: Morsel) raises:
        if worker_id < 0 or worker_id >= len(self._slots):
            raise Error(
                "pipeline_exec: the string-keyed aggregation sink"
                " holds "
                + String(len(self._slots))
                + " worker slots, got worker "
                + String(worker_id)
            )
        ref slot = self._slots[worker_id][]
        if not slot.started:
            slot.map = Optional(
                MapOp(
                    self._expr_ids.copy(),
                    self._names.copy(),
                    ArcPointer(copy=self._exprs),
                )
            )
            slot.started = True
        var selected = morsel.num_rows()
        if morsel.batch.has_selection_mask():
            selected = morsel.batch.selection_mask_true_count()
        if selected == 0:
            return
        var partition_id = morsel.partition_id
        var origin_hint = morsel.origin_hint
        _ = slot.map.value().execute(morsel)
        var dense = materialize_selection_if_present(morsel^.take_batch())
        var nk = self._nk
        var na = len(self._funcs)
        var keys = List[StrKeyRows]()
        var fixed_keys = List[KeyColumn]()
        for k in range(nk):
            var rows = StrKeyRows()
            if self._fixed[k] != KEY_DTYPE_NONE:
                var kc = read_key_column(
                    dense,
                    k,
                    selected,
                    self._fixed[k],
                    self._schema,
                    k,
                    self._key_labels[k],
                )
                var declared = self._schema.field_arrow_type(k)
                if kc.arrow != declared:
                    raise Error(
                        "pipeline_exec: "
                        + self._key_labels[k]
                        + " is a "
                        + String(kc.arrow)
                        + " column, and the sink declares the key "
                        + String(declared)
                    )
                keys.append(rows^)
                fixed_keys.append(kc^)
                continue
            fixed_keys.append(KeyColumn())
            if not read_string_keys(
                rows,
                dense,
                k,
                selected,
                self._by_code,
                self._key_labels[k],
                slot.intern,
                slot.reservation,
            ):
                raise self._refused(
                    slot.intern.too_many,
                    "distinct key strings",
                    slot.intern.denied_bytes,
                )
            keys.append(rows^)
        var args = List[WideColumn]()
        var distinct_args = List[DistinctColumn]()
        for i in range(na):
            if self._funcs[i] == AGG_COUNT_DISTINCT:
                args.append(WideColumn())
                distinct_args.append(
                    read_distinct_column(
                        slot.distinct,
                        i,
                        dense,
                        self._arg_col[i],
                        selected,
                        self._where,
                        self._labels[i],
                        self._pool,
                        slot.reservation,
                    )
                )
                continue
            distinct_args.append(DistinctColumn())
            if self._arg_col[i] < 0:
                args.append(WideColumn())
            else:
                args.append(
                    widen_column(
                        self._funcs[i],
                        dense,
                        self._arg_col[i],
                        selected,
                        self._labels[i],
                    )
                )
                if keeps_values(self._funcs[i]):
                    reserve_wide(
                        slot.reservation,
                        args[i],
                        selected,
                        self._where,
                        self._pool,
                    )
        if self._by_position:
            if not slot.positions.begin(
                self._funcs, args, self._labels, partition_id, origin_hint
            ):
                raise self._refused(
                    False,
                    "float folds by source position",
                    slot.positions.denied_bytes,
                )
        for r in range(selected):
            var h = STRING_KEY_SEED
            for k in range(nk):
                var at = self._cell_at[k]
                if self._fixed[k] != KEY_DTYPE_NONE:
                    ref kc = fixed_keys[k]
                    var w = kc.width
                    var null = len(kc.null) > 0 and kc.null[r] != 0
                    for j in range(w):
                        if null:
                            slot.scratch_nulls[at + j] = 1
                            slot.scratch_cells[at + j] = 0
                            h = mix64(h ^ NULL_KEY_HASH)
                        else:
                            var c = kc.cells[r * w + j]
                            slot.scratch_nulls[at + j] = 0
                            slot.scratch_cells[at + j] = c
                            h = mix64(h ^ UInt64(c.cast[DType.uint64]()))
                    continue
                if keys[k].null[r] != 0:
                    slot.scratch_nulls[at] = 1
                    slot.scratch_cells[at] = 0
                else:
                    slot.scratch_nulls[at] = 0
                    slot.scratch_cells[at] = keys[k].ids[r]
                h = mix64(h ^ keys[k].hashes[r])
            var g = slot.table.find_or_insert(
                h, slot.scratch_cells, slot.scratch_nulls, slot.reservation
            )
            if g < 0:
                raise self._refused(
                    slot.table.too_many,
                    "groups",
                    slot.table.denied_bytes,
                )
            # The first of the group's cells in this morsel's grain, when the
            # sink folds floats by position.
            var base = -1
            if slot.positions.np > 0:
                base = slot.positions.row_for(g)
                if base < 0:
                    raise self._refused(
                        False,
                        "float folds by source position",
                        slot.positions.denied_bytes,
                    )
            for i in range(na):
                if base >= 0 and slot.positions.slot_of[i] >= 0:
                    slot.positions.fold(base, i, self._funcs[i], args[i], r)
                elif self._funcs[i] == AGG_COUNT_DISTINCT:
                    admit_distinct(
                        slot.distinct,
                        i,
                        g,
                        distinct_args[i],
                        r,
                        self._where,
                        self._pool,
                        slot.reservation,
                    )
                elif self._arg_col[i] < 0:
                    slot.table.cells[g * na + i].count += 1
                else:
                    fold_wide(
                        slot.table.cells[g * na + i],
                        self._funcs[i],
                        args[i],
                        r,
                        self._labels[i],
                    )
                    if keeps_values(self._funcs[i]):
                        keep_wide(slot.values, i, g, args[i], r)

    def combine(mut self, mut pipeline: PipelineExecution) raises -> None:
        var nk = self._nk
        var nc = self._nc
        var na = len(self._funcs)
        var scratch_cells = List[Int64]()
        var scratch_nulls = List[UInt8]()
        for _ in range(nc):
            scratch_cells.append(0)
            scratch_nulls.append(0)
        var distinct = DistinctMerge(na, WorkerReservation(self._pool.share()))
        var values = ValueMerge(na, WorkerReservation(self._pool.share()))
        # By position: each worker's grains and the merged group of each of
        # its groups, merged after every worker's table.
        var positions = List[GroupPositions]()
        var group_maps = List[List[Int]]()
        for w in range(len(self._slots)):
            ref slot = self._slots[w][]
            ref t = slot.table
            # The merged group of each of this worker's groups.
            var group_map = List[Int](capacity=t.n)
            # The merge id of each string of this worker, -1 until a group
            # uses it.
            # Drawn from the pool before it is made, given back after.
            var remap_bytes = 4 * slot.intern.n
            if not self._merge_reservation.try_grow(remap_bytes):
                raise self._refused(False, "merge id array", remap_bytes)
            var remap = List[Int32](length=slot.intern.n, fill=-1)
            for g in range(t.n):
                for c in range(nc):
                    scratch_nulls[c] = t.nulls[g * nc + c]
                    scratch_cells[c] = t.keys[g * nc + c]
                for k in range(nk):
                    var at = self._cell_at[k]
                    if self._fixed[k] != KEY_DTYPE_NONE:
                        continue
                    if t.nulls[g * nc + at] != 0:
                        continue
                    var id = Int(t.keys[g * nc + at])
                    var mid = Int(remap[id])
                    if mid < 0:
                        mid = self._merge_intern.intern(
                            slot.intern.value(id),
                            slot.intern.hashes[id],
                            self._merge_reservation,
                        )
                        if mid < 0:
                            raise self._refused(
                                self._merge_intern.too_many,
                                "distinct key strings",
                                self._merge_intern.denied_bytes,
                            )
                        remap[id] = Int32(mid)
                    scratch_cells[at] = Int64(mid)
                var mg = self._merged.find_or_insert(
                    t.hashes[g],
                    scratch_cells,
                    scratch_nulls,
                    self._merge_reservation,
                )
                if mg < 0:
                    raise self._refused(
                        self._merged.too_many,
                        "groups",
                        self._merged.denied_bytes,
                    )
                group_map.append(mg)
                for i in range(na):
                    merge_cell(
                        self._merged.cells[mg * na + i],
                        t.cells[g * na + i],
                        self._funcs[i],
                        self._labels[i],
                    )
            self._merge_reservation.release(remap_bytes)
            distinct.merge_worker(
                slot.distinct,
                group_map,
                self._merged.cells,
                na,
                self._where,
                self._labels,
                self._pool,
            )
            values.merge_worker(slot.values, group_map, self._where, self._pool)
            # This worker is merged: free its tables and return its memory.
            slot.table = GroupTable(nc, na, self._max_groups)
            slot.intern = InternTable(self._max_strings)
            slot.distinct = DistinctSlot(na)
            slot.values = ValueSlot(na)
            slot.reservation.give_back_all()
            # Its grains move out with their own reservation.
            if self._by_position:
                var moved = GroupPositions(WorkerReservation(self._pool.share()))
                swap(moved, slot.positions)
                positions.append(moved^)
                group_maps.append(group_map^)
        if self._by_position:
            merge_positions(
                positions,
                group_maps,
                self._merged.cells,
                self._funcs,
                self._labels,
                self._where,
            )
            for w in range(len(positions)):
                positions[w].reservation.give_back_all()
        distinct.finish()
        values.finish(
            self._merged.cells,
            self._funcs,
            self._fractions,
            self._methods,
            self._merged.n,
            self._where,
            self._pool,
        )
        self._combined = True

    def finalize(mut self) raises:
        pass

    def take_output(mut self) raises -> RecordBatch:
        if not self._combined:
            raise Error(
                "pipeline_exec: the string-keyed aggregation sink was"
                " read before it was combined"
            )
        var n = self._merged.n
        var nk = self._nk
        var na = len(self._funcs)
        if n == 0:
            self._merge_reservation.give_back_all()
            return empty_batch_like_schema(self._schema)
        var builder = RecordBatchBuilder()
        for k in range(nk):
            if self._fixed[k] != KEY_DTYPE_NONE:
                builder.add_column(
                    key_output_column(
                        self._merged.keys,
                        self._merged.nulls,
                        self._nc,
                        self._cell_at[k],
                        n,
                        self._schema,
                        k,
                    )
                )
                continue
            builder.add_column(
                string_key_column(
                    self._merge_intern,
                    self._merged.keys,
                    self._merged.nulls,
                    self._nc,
                    self._cell_at[k],
                    n,
                )
            )
        for i in range(na):
            builder.add_column(
                agg_result_column_rows(
                    self._funcs[i],
                    self._merged.cells,
                    i,
                    na,
                    n,
                    self._schema,
                    nk + i,
                    self._labels[i],
                )
            )
        var out = builder.build(self._schema.copy())
        self._merged = GroupTable(self._nc, na, self._max_groups)
        self._merge_intern = InternTable(self._max_strings)
        self._merge_reservation.give_back_all()
        return out^
