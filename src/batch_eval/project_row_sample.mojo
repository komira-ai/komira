# =============================================================================
# project_row_sample: the projection arm for EXPR_ROW_SAMPLE
# =============================================================================
#
# One arm of `eval_column._eval_column_expr`. A row sample hashes an INT64 id
# column under a seed (`hashing.row_sample`) and answers one of
#
#   * KEY      -> INT64, the row's sort key;
#   * IN_RANGE -> BOOLEAN, whether the row's hash lies in `[lo, hi)`;
#   * MIX      -> INT64, the hash of the pair of its two id columns.
#
# The output type is the one `walk_expr_field` declares. A NULL id (for MIX,
# either id) gives a NULL row. An id child that is not INT64 is refused by name;
# no cast is inserted, since a hash over another width would not be the hash of
# the id. The kernels are in `kernels.row_sample`.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.schema import RecordBatch
from byte_buffer.heap_region import HeapRegion
from kernels.row_sample import (
    row_sample_in_range_array,
    row_sample_key_array,
    row_sample_mix_array,
)
from plan_expr.expr import Expr, RSM_IN_RANGE, RSM_KEY, RSM_MIX

from .eval_column import _eval_column_expr


def _int64_id_column(
    child: Expr, batch: RecordBatch
) raises -> Column[HeapRegion]:
    """Evaluate one id child, refusing a column that is not INT64."""
    var col = _eval_column_expr(child, batch)
    if col.arrow_type != ArrowType.INT64:
        raise Error(
            "PipelineCompiler: EXPR_ROW_SAMPLE id must be INT64, got "
            + String(col.arrow_type)
        )
    return col^


def _project_row_sample(
    expr: Expr, batch: RecordBatch
) raises -> Column[HeapRegion]:
    """Evaluate the id child (MIX: both), then the kernel of the op."""
    var op = expr.row_sample_op()
    if op == RSM_KEY:
        var ids = _int64_id_column(expr.row_sample_child_ref(0), batch)
        return Column.from_primitive[DType.int64](
            row_sample_key_array(
                expr.row_sample_seed(), ids.as_primitive[DType.int64]()
            )
        )
    if op == RSM_IN_RANGE:
        var ids = _int64_id_column(expr.row_sample_child_ref(0), batch)
        return Column.from_boolean(
            row_sample_in_range_array(
                expr.row_sample_seed(),
                expr.row_sample_lo(),
                expr.row_sample_hi(),
                expr.row_sample_has_hi(),
                ids.as_primitive[DType.int64](),
            )
        )
    if op == RSM_MIX:
        var a = _int64_id_column(expr.row_sample_child_ref(0), batch)
        var b = _int64_id_column(expr.row_sample_child_ref(1), batch)
        return Column.from_primitive[DType.int64](
            row_sample_mix_array(
                a.as_primitive[DType.int64](), b.as_primitive[DType.int64]()
            )
        )
    raise Error(
        "PipelineCompiler: EXPR_ROW_SAMPLE op "
        + String(Int(op))
        + " is not a row-sample op this evaluator knows"
    )
