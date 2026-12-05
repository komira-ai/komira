# =============================================================================
# plan_wire_zone — `ZoneGapPolicy` and `ZoneFoldPolicy` on the wire
# =============================================================================
#
# The two policies of `WireZoneConvert` (plan.proto) are the engine's
# `ZONE_GAP_*` and `ZONE_FOLD_*` (`plan_expr/zone_policy.mojo`), wire =
# engine + 1, like the UDF enums of plan.proto (`plan_wire_udf.mojo`). They
# are declared in plan.proto beside their message, not in
# plan_vocabulary.proto, so they are not spaces of the derived vocabulary.
#
# Encoding an undeclared engine value raises; decoding refuses wire 0
# (UNSPECIFIED, the value a writer that never set the field leaves) and every
# number past the last value, as PLAN_WIRE_MALFORMED naming the field. proto3
# keeps an unknown enum number intact, and a decoder that guessed one would
# change what the conversion does with a skipped or a repeated wall clock.
# =============================================================================

from plan_proto.plan import ZoneFoldPolicy, ZoneGapPolicy
from plan_expr.zone_policy import (
    ZONE_FOLD_LATER,
    ZONE_GAP_BEFORE_TRANSITION,
    zone_fold_policy_is_declared,
    zone_gap_policy_is_declared,
)

from .plan_wire_codec import PLAN_WIRE_MALFORMED


def zone_gap_to_wire(gap: UInt8) raises -> ZoneGapPolicy:
    """The wire value of the engine's `ZONE_GAP_*` `gap`, or a refusal."""
    if not zone_gap_policy_is_declared(gap):
        raise Error(
            PLAN_WIRE_MALFORMED + ": zone gap policy " + String(Int(gap))
            + " is not one of the engine's ZONE_GAP_* values"
        )
    return ZoneGapPolicy(Int(gap) + 1)


def zone_fold_to_wire(fold: UInt8) raises -> ZoneFoldPolicy:
    """The wire value of the engine's `ZONE_FOLD_*` `fold`, or a refusal."""
    if not zone_fold_policy_is_declared(fold):
        raise Error(
            PLAN_WIRE_MALFORMED + ": zone fold policy " + String(Int(fold))
            + " is not one of the engine's ZONE_FOLD_* values"
        )
    return ZoneFoldPolicy(Int(fold) + 1)


def _policy_from_wire(n: Int, last_engine: Int, what: String) raises -> UInt8:
    if n <= 0 or n > last_engine + 1:
        raise Error(
            PLAN_WIRE_MALFORMED + ": " + what + " is " + String(n) + ", which"
            + (" is UNSPECIFIED" if n == 0 else " is not one of its values")
        )
    return UInt8(n - 1)


def zone_gap_from_wire(w: ZoneGapPolicy) raises -> UInt8:
    """The engine's `ZONE_GAP_*` value of wire `w`, or a refusal."""
    return _policy_from_wire(
        w.number(), Int(ZONE_GAP_BEFORE_TRANSITION), "WireZoneConvert.gap"
    )


def zone_fold_from_wire(w: ZoneFoldPolicy) raises -> UInt8:
    """The engine's `ZONE_FOLD_*` value of wire `w`, or a refusal."""
    return _policy_from_wire(
        w.number(), Int(ZONE_FOLD_LATER), "WireZoneConvert.fold"
    )
