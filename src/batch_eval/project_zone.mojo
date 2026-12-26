# =============================================================================
# project_zone: the EXPR_ZONE_CONVERT projection arm
# =============================================================================
#
# Only "UTC" is served in this slice, and in UTC all three shapes (localize a
# naive value, convert to local, retag a zoned value) keep the tick count: the
# offset added is 0. So the arm returns the child's ticks and validity under
# the child's timestamp unit, NULL staying NULL. The time zone of the result
# (`result_tz`) is metadata of the declared Field, not of the Column; the
# projection route carries it from the output schema.
#
# Any other zone name is refused by `check_zone_convert_served`, which lowering
# also runs once per expression; this is the second line of defence.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.schema import RecordBatch
from byte_buffer.heap_region import HeapRegion
from plan_expr.expr import Expr
from plan_expr.zone_convert import check_zone_convert_served

from .column_decimal import _expr_name_hint, _resolve_temporal_arrow_type
from .eval_column import _eval_column_expr


def _project_zone_convert(expr: Expr, batch: RecordBatch) raises -> Column[HeapRegion]:
    """The `EXPR_ZONE_CONVERT` arm of `_eval_column_expr`."""
    check_zone_convert_served(expr.zone_convert_zone(), expr.zone_convert_result_tz())
    var child_col = _eval_column_expr(expr.zone_convert_child_ref(), batch)
    var src_at = _resolve_temporal_arrow_type(
        child_col, batch, _expr_name_hint(expr.zone_convert_child_ref())
    )
    if not (
        src_at == ArrowType.TIMESTAMP
        or src_at == ArrowType.TIMESTAMP_S
        or src_at == ArrowType.TIMESTAMP_MS
        or src_at == ArrowType.TIMESTAMP_US
        or src_at == ArrowType.TIMESTAMP_NS
    ):
        raise Error(
            "PipelineCompiler: EXPR_ZONE_CONVERT child must be TIMESTAMP_*,"
            " got type_id=" + String(Int(child_col.arrow_type.type_id))
        )
    # `as_primitive` rebases a sliced window to offset 0 for values and
    # validity, so the copy honours the child's offset.
    var ticks = child_col.as_primitive[DType.int64]()
    var out = Column.from_primitive[DType.int64](ticks^)
    out.arrow_type = src_at
    return out^
