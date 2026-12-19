# =============================================================================
# zone_convert — the rules of `EXPR_ZONE_CONVERT` that need no zone data
# =============================================================================
#
# docs/design/time_zone_conversion.md, section 2. A zoned timestamp is an
# Arrow timestamp whose `Field._tz` is not empty: UTC ticks with the zone as
# metadata. `EXPR_ZONE_CONVERT` (expr.mojo) reads or writes a wall clock in a
# zone; this module holds what every reader of that node shares:
#
#   * the gap and fold policy vocabularies (`ZONE_GAP_*`, `ZONE_FOLD_*`,
#     declared in the leaf `zone_policy.mojo`), read by a localize only;
#   * `zone_convert_shape`: which of the three shapes a node is, from its
#     child's field, or the refusal (ZONE_CONVERT_BAD_SHAPE) of every other
#     combination;
#   * `zone_convert_result_field`: the result's field, the typing arm of
#     `walk_expr_field`;
#   * `check_zone_convert_served`: the refusal (ZONE_CONVERT_NOT_SERVED) of
#     every zone but "UTC", which needs no rule data. Lowering and the kernel
#     both call it, so there is one list of served zones.
# =============================================================================

from arrow.schema import Field
from arrow.arrow_types import ArrowType
from plan_expr.zone_policy import (
    ZONE_FOLD_ERROR,
    ZONE_FOLD_NULL,
    ZONE_GAP_ERROR,
    ZONE_GAP_NULL,
    ZONE_SHAPE_LOCALIZE,
    ZONE_SHAPE_RETAG,
    ZONE_SHAPE_TO_LOCAL,
    zone_fold_policy_is_declared,
    zone_gap_policy_is_declared,
)


comptime ZONE_CONVERT_BAD_SHAPE: String = "ZONE_CONVERT_BAD_SHAPE"
comptime ZONE_CONVERT_NOT_SERVED: String = "ZONE_CONVERT_NOT_SERVED"

comptime ZONE_UTC: String = "UTC"
"""The one zone served before the rule data lands: it needs none."""


def _bad_shape(why: String) -> Error:
    return Error(ZONE_CONVERT_BAD_SHAPE + ": " + why)


def zone_convert_shape(
    child: Field, zone: String, result_tz: String, gap: UInt8, fold: UInt8
) raises -> UInt8:
    """The shape (`ZONE_SHAPE_*`) of a zone conversion of a `child` field, or
    a ZONE_CONVERT_BAD_SHAPE refusal naming what is wrong.

    The child must be a timestamp. A naive child needs a non-empty
    `result_tz` and `zone` (a localize); a zoned child needs exactly one of
    `zone` (a to-local) and `result_tz` (a retag). The policies must be
    declared, and a to-local or a retag, which reads none, must leave both at
    their defaults (`ZONE_GAP_ERROR`, `ZONE_FOLD_ERROR`)."""
    if not child.arrow_type.is_timestamp():
        raise _bad_shape(
            "the child of a zone conversion is a timestamp, got type_id="
            + String(Int(child.arrow_type.type_id))
        )
    if not zone_gap_policy_is_declared(gap):
        raise _bad_shape("gap policy " + String(Int(gap)) + " is not declared")
    if not zone_fold_policy_is_declared(fold):
        raise _bad_shape("fold policy " + String(Int(fold)) + " is not declared")
    var naive = child._tz.byte_length() == 0
    var has_zone = zone.byte_length() > 0
    var has_result = result_tz.byte_length() > 0
    if naive:
        if not has_result:
            raise _bad_shape(
                "a naive child with an empty result_tz converts nothing"
            )
        if not has_zone:
            raise _bad_shape(
                "a localize reads its child in a zone, and zone is empty"
            )
        return ZONE_SHAPE_LOCALIZE
    if has_zone and has_result:
        raise _bad_shape(
            "a zoned child with both zone and result_tz set: a to-local"
            " leaves result_tz empty and a retag leaves zone empty"
        )
    if not has_zone and not has_result:
        raise _bad_shape(
            "a zoned child with zone and result_tz both empty converts nothing"
        )
    if gap != ZONE_GAP_ERROR or fold != ZONE_FOLD_ERROR:
        raise _bad_shape(
            "a to-local or a retag reads no gap or fold policy, so both stay"
            " GAP_ERROR and FOLD_ERROR"
        )
    if has_zone:
        return ZONE_SHAPE_TO_LOCAL
    return ZONE_SHAPE_RETAG


def zone_convert_result_field(
    child: Field, result_tz: String, gap: UInt8, fold: UInt8
) -> Field:
    """The result field of a zone conversion of `child`: the child's unit and
    nullability under the zone tag `result_tz` ("" for a naive result). A
    `*_NULL` policy can make a row NULL, so it makes the result nullable. A
    child that is not a timestamp gives a NULL-typed field, as every arm of
    `walk_expr_field` does for an operand it cannot type; the plan check
    refuses that node by name (`zone_convert_shape`)."""
    if not child.arrow_type.is_timestamp():
        return Field("zone_convert", ArrowType.NULL, True)
    var f = child.copy()
    f.name = String("zone_convert")
    f._tz = result_tz
    if gap == ZONE_GAP_NULL or fold == ZONE_FOLD_NULL:
        f.nullable = True
    return f^


def check_zone_convert_served(zone: String, result_tz: String) raises:
    """Refuse, by name, a zone that is not served yet. Only "UTC" is, since it
    needs no rule data; an empty name (no zone) passes. Both the zone read or
    written and the result's tag are checked."""
    _check_served(zone)
    _check_served(result_tz)


def _check_served(name: String) raises:
    if name.byte_length() == 0 or name == ZONE_UTC:
        return
    raise Error(
        ZONE_CONVERT_NOT_SERVED + ': time zone "' + name
        + '" is not served yet: only "UTC" is'
    )
