# =============================================================================
# timestamp_difference — the type of a timestamp less a timestamp
# =============================================================================
#
# A timestamp less a timestamp of the same unit is a duration of that unit
# (TIMESTAMP, with no unit, is microseconds). Timestamps of different units
# have no duration type: the field walk leaves such a pair to its generic
# path, and the projection and `field_for_expr` refuse it with
# `timestamp_unit_mismatch`.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.schema import Field


def timestamp_difference_type(left: ArrowType, right: ArrowType) -> ArrowType:
    """The duration type of `left - right` for two timestamp types: the
    duration of their common unit (TIMESTAMP is microseconds), or
    `ArrowType.NULL` when the units differ."""
    var lu = left
    var ru = right
    if lu == ArrowType.TIMESTAMP:
        lu = ArrowType.TIMESTAMP_US
    if ru == ArrowType.TIMESTAMP:
        ru = ArrowType.TIMESTAMP_US
    if lu != ru:
        return ArrowType.NULL
    if lu == ArrowType.TIMESTAMP_S:
        return ArrowType.DURATION_S
    if lu == ArrowType.TIMESTAMP_MS:
        return ArrowType.DURATION_MS
    if lu == ArrowType.TIMESTAMP_NS:
        return ArrowType.DURATION_NS
    return ArrowType.DURATION_US


def timestamp_unit_mismatch(left: ArrowType, right: ArrowType) -> String:
    """The error text for subtracting timestamps of different units."""
    return (
        "cannot subtract timestamps of different units: "
        + String(left)
        + " and "
        + String(right)
    )


def timestamp_difference_field(left: Field, right: Field) -> Optional[Field]:
    """The field of `left - right` when both are timestamps of one unit: the
    duration of that unit, nullable when either side is; None otherwise."""
    if not (left.arrow_type.is_timestamp() and right.arrow_type.is_timestamp()):
        return None
    var unit = timestamp_difference_type(left.arrow_type, right.arrow_type)
    if unit == ArrowType.NULL:
        return None
    return Field("expr", unit, left.nullable or right.nullable)
