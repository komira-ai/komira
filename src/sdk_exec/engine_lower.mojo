# =============================================================================
# engine_lower -- LoweringInputs from the context's footers, and the lowering call
# =============================================================================
#
# `lowering_inputs` walks the (optimized) plan in the order the cutter does and
# appends one scan's facts per scan from `ctx.footers`, the same cache the
# binder read, so the plan the binder saw and the plan that is lowered read one
# version of each file. A Parquet scan of the local file system reads the facts
# of each of its files (`add_parquet_files_scan`). A scan of a remote store (an S3 or GCS bucket, an Azure container) has no
# facts here: the context's footers read the local file system only, so its
# segment records no row estimate, and its footers are first read when the
# engine runs it. A join is descended
# into left child first, then right, as the cutter walks it whichever side
# builds; every join is, the ones the cutter then refuses included, so the
# facts of a refused join's scans are read before the refusal. An as-of join
# is descended the same way, left child first, then right. A window
# (PARTITION_BY) node and a partition top-n (PARTITION_TOPN) node are
# descended into their child. Any other node
# the cutter does not cut is not descended into: the cutter refuses it by name
# before it asks for any scan below, so no facts are read for a plan that
# cannot lower. A shared-subplan reference (PLAN_CSE_REF) is a leaf with no
# scan: the cutter reads the scans of the subplan it names where the canonical
# subtree stands.
#
# An Iceberg table scan (a binding of kind `komira.iceberg.table`)
# is planned here: `plan_iceberg_scan` reads the table's metadata, manifest
# list and manifests, prunes by the filter the optimizer pushed into the scan,
# and matches the delete files to the data files that remain; the resulting
# `IcebergScanSpec` is the scan's fact. It reads no Parquet footer and records
# no row estimate. A table whose metadata cannot be planned (a delete form the
# reader lacks, a path off the local file system) refuses here, at step
# `lower`, naming the cause.

from host_profile.host_profile import HostProfile
from iceberg_scan.scan_planner import plan_iceberg_scan
from iceberg_scan.table_ref import is_iceberg_binding
from lowering.lower import lower
from lowering.lowered_plan import LoweredPlan, LoweringInputs
from parquet_footers.lowering_facts import add_parquet_files_scan
from plan_ir.logical_plan import (
    LogicalPlan,
    PLAN_AGGREGATE,
    PLAN_ASOF_JOIN,
    PLAN_DISTINCT,
    PLAN_FILTER,
    PLAN_JOIN,
    PLAN_LIMIT,
    PLAN_PARTITION_BY,
    PLAN_PARTITION_TOPN,
    PLAN_PROJECT,
    PLAN_SCAN,
    PLAN_SORT,
    PLAN_TOPN,
    PLAN_UNION,
    PLAN_UNNEST,
)
from scan_source.source_variant import (
    SOURCE_VARIANT_IN_MEMORY,
    SOURCE_VARIANT_PARQUET,
)
from udf_host.runtime import UdfBinding

from .engine_context import EngineContext


def _add_scan_facts(
    mut inputs: LoweringInputs, node: LogicalPlan, ctx: EngineContext
) raises:
    ref sd = node.scan_data_ref()
    if sd.source.tag == SOURCE_VARIANT_PARQUET:
        ref ps = sd.source._parquet.value()
        if not ps.fs_descriptor.is_local():
            inputs.add_scan()
            return
        add_parquet_files_scan(inputs, ctx.footers, ps)
        return
    if is_iceberg_binding(sd.source):
        var planned = plan_iceberg_scan(sd.source.binding_ref(), sd.filter)
        inputs.add_iceberg_scan(planned.spec.copy())
        return
    # An in-memory, CSV, JSON Lines or ORC scan: no facts here; the cutter
    # serves each from the scan itself.
    inputs.add_scan()


def _collect(
    mut inputs: LoweringInputs, node: LogicalPlan, ctx: EngineContext
) raises:
    var tag = node.tag
    if tag == PLAN_SCAN:
        _add_scan_facts(inputs, node, ctx)
    elif tag == PLAN_FILTER:
        _collect(inputs, node.filter_data_ref().child[], ctx)
    elif tag == PLAN_PROJECT:
        _collect(inputs, node.project_data_ref().child[], ctx)
    elif tag == PLAN_LIMIT:
        _collect(inputs, node.limit_data_ref().child[], ctx)
    elif tag == PLAN_AGGREGATE:
        _collect(inputs, node.aggregate_data_ref().child[], ctx)
    elif tag == PLAN_DISTINCT:
        _collect(inputs, node.distinct_data_ref().child[], ctx)
    elif tag == PLAN_SORT:
        _collect(inputs, node.sort_data_ref().child[], ctx)
    elif tag == PLAN_TOPN:
        _collect(inputs, node.topn_data_ref().child[], ctx)
    elif tag == PLAN_PARTITION_BY:
        _collect(inputs, node.partition_by_data_ref().child[], ctx)
    elif tag == PLAN_UNNEST:
        _collect(inputs, node.unnest_data_ref().child[], ctx)
    elif tag == PLAN_PARTITION_TOPN:
        _collect(inputs, node.partition_topn_data_ref().child[], ctx)
    elif tag == PLAN_JOIN:
        _collect(inputs, node.join_data_ref().left[], ctx)
        _collect(inputs, node.join_data_ref().right[], ctx)
    elif tag == PLAN_ASOF_JOIN:
        _collect(inputs, node.asof_join_data_ref().left[], ctx)
        _collect(inputs, node.asof_join_data_ref().right[], ctx)
    elif tag == PLAN_UNION:
        # Branch order is the cutter's order.
        ref ud = node.union_data_ref()
        for i in range(len(ud.children)):
            _collect(inputs, ud.children[i][], ctx)


def lowering_inputs(
    plan: LogicalPlan, ctx: EngineContext
) raises -> LoweringInputs:
    """The facts of every scan of `plan`, in scan pre-order, from `ctx.footers`.

    Raises:
        Error naming the file when a footer does not read or the file was
        replaced since its footer was read.
    """
    var inputs = LoweringInputs()
    _collect(inputs, plan, ctx)
    return inputs^


def lower_for_context(
    plan: LogicalPlan, ctx: EngineContext
) raises -> LoweredPlan:
    """`lower(plan, ctx.host_profile, inputs)`, with the inputs built from the
    context's footers."""
    var inputs = lowering_inputs(plan, ctx)
    return lower(plan, ctx.host_profile, inputs)


def lower_for_context(
    plan: LogicalPlan, ctx: EngineContext, ref udfs: UdfBinding
) raises -> LoweredPlan:
    """`lower_for_context(plan, ctx)` with the plan's UDFs: the `UdfRef` of
    each, in the binding's index order, which is the index the plan's calls
    name (`LoweringInputs.add_udf`)."""
    var inputs = lowering_inputs(plan, ctx)
    for i in range(udfs.count()):
        inputs.add_udf(udfs.ref_at(i).copy())
    return lower(plan, ctx.host_profile, inputs)
