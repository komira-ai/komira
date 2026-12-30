# =============================================================================
# zone_policy — the vocabularies of `EXPR_ZONE_CONVERT`, with no imports
# =============================================================================
#
# A leaf, like `partition_frame.mojo`: `expr.mojo` names the defaults
# (`ZONE_GAP_ERROR`, `ZONE_FOLD_ERROR`) and must not pull `arrow.schema` into
# its closure, so the rules that need a `Field` live in `zone_convert.mojo`.
# =============================================================================


# --- The gap policy: a local time the clock skipped (a localize only) ---
comptime ZONE_GAP_ERROR: UInt8 = 0
"""Raise, naming the zone and the local time."""
comptime ZONE_GAP_NULL: UInt8 = 1
"""The row is NULL."""
comptime ZONE_GAP_OFFSET_BEFORE: UInt8 = 2
"""Read the wall clock in the offset before the gap (DuckDB)."""
comptime ZONE_GAP_TRANSITION: UInt8 = 3
"""The transition instant (pandas `shift_forward`)."""
comptime ZONE_GAP_BEFORE_TRANSITION: UInt8 = 4
"""One tick of the child's unit before the transition (pandas
`shift_backward`)."""

# --- The fold policy: a local time the clock showed twice (a localize only) ---
comptime ZONE_FOLD_ERROR: UInt8 = 0
"""Raise, naming the zone and the local time."""
comptime ZONE_FOLD_NULL: UInt8 = 1
"""The row is NULL."""
comptime ZONE_FOLD_EARLIER: UInt8 = 2
"""The earlier of the two instants."""
comptime ZONE_FOLD_LATER: UInt8 = 3
"""The later of the two instants (DuckDB)."""

# --- The three shapes ---
comptime ZONE_SHAPE_LOCALIZE: UInt8 = 0
"""A naive child read as a wall clock in `zone`; the result is tagged
`result_tz`."""
comptime ZONE_SHAPE_TO_LOCAL: UInt8 = 1
"""A zoned child; the result is the naive wall clock in `zone`."""
comptime ZONE_SHAPE_RETAG: UInt8 = 2
"""A zoned child; the same ticks tagged `result_tz`."""

def zone_gap_policy_is_declared(gap: UInt8) -> Bool:
    """True iff `gap` is one of the `ZONE_GAP_*` values."""
    return gap <= ZONE_GAP_BEFORE_TRANSITION


def zone_fold_policy_is_declared(fold: UInt8) -> Bool:
    """True iff `fold` is one of the `ZONE_FOLD_*` values."""
    return fold <= ZONE_FOLD_LATER
