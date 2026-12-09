# =============================================================================
# cut_scan_arrow_ipc -- the cutter's source arm for an Arrow IPC file scan
# =============================================================================
#
# A scan of one local Arrow IPC file (`SOURCE_VARIANT_ARROW_UNCOMPRESSED`,
# `_LZ4_FRAME` and `_ZSTD`, the three spellings of the `komira.arrow.ipc`
# binding the Arrow readers bind to) opens a SOURCE_ARROW_IPC pipeline. The
# codec is not part of the spec: the file says how each of its batches is
# compressed and the reader follows it. The spec names the file and the schema
# it is read at: the scan's projection, in its order, at the types the plan was
# bound at, so the columns the query does not read are never handed on and the
# file is never inferred again. A pushed filter becomes an operator (the Arrow
# kind declares no pushdown, so only a hand-built plan carries one): the file is
# then read at its full schema, the filter runs over it, and the projection
# follows as an operator.
#
# Pure: this module opens no file. The source checks the file against the spec
# when the segment runs (`pipeline_exec.source_arrow_ipc`).
#
# Refused (LOWERING_UNCUTTABLE_NODE): a projection that names a column the
# scan's schema does not hold, which no reader can deliver.
# =============================================================================

from containers.slab import Slab
from lowering.cut_scan_jsonl import _projected
from lowering.cut_state import _Pipe
from plan_expr.expr import Expr
from plan_ir.logical_plan import LogicalPlan
from physical_plan.physical_plan import (
    MorselOp,
    SOURCE_ARROW_IPC,
    SourceSpecPod,
)


comptime _WHAT: StaticString = "an Arrow IPC scan"


def _open_arrow_ipc_scan(
    node: LogicalPlan,
    idx: Int,
    var proj: Optional[List[String]],
    var pushed: Optional[Expr],
) raises -> _Pipe:
    """The pipeline a PLAN_SCAN node over an Arrow IPC source opens."""
    ref binding = node.scan_data_ref().source.binding_ref()
    var path = binding.params.get_str(String("path"))
    var full = binding.source_schema()
    if not pushed:
        var read = full.copy()
        if proj:
            read = _projected(node, full, proj.value(), String(_WHAT))
        return _Pipe(
            SOURCE_ARROW_IPC,
            SourceSpecPod.arrow_ipc(path^, read.copy()),
            read^,
            idx,
        )
    # A pushed filter reads the columns of the whole file: it may name a
    # column the projection leaves out.
    var pipe = _Pipe(
        SOURCE_ARROW_IPC,
        SourceSpecPod.arrow_ipc(path^, full.copy()),
        full.copy(),
        idx,
    )
    pipe.append_op(MorselOp.filter(pushed.take()))
    if proj:
        ref cols = proj.value()
        var exprs = Slab[Expr]()
        var names = List[String]()
        for i in range(len(cols)):
            exprs.append(Expr.col_ref(cols[i]))
            names.append(String(cols[i]))
        pipe.schema = _projected(node, full, cols, String(_WHAT))
        pipe.append_op(MorselOp.project(exprs^, names^))
        pipe.has_project = True
    return pipe^
