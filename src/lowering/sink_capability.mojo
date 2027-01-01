# =============================================================================
# sink_capability -- lowering's admission of the sinks it cut
# =============================================================================
#
# The table of served sink triples is `physical_plan.sink_capability`, which
# the executor checks too. Lowering admits each segment it cut against it:
# `admit_segment` raises `LOWERING_SINK_UNSERVED` for a triple with no row, so
# a plan whose sink nothing can run is refused at lowering and is never turned
# into some other sink.
# =============================================================================

from physical_plan.physical_plan import SegmentDescPod
from physical_plan.sink_capability import is_sink_served, unserved_sink_reason
from lowering.lowered_plan import LOWERING_SINK_UNSERVED


def admit_segment(segment: SegmentDescPod) raises:
    """Raise `LOWERING_SINK_UNSERVED`, naming the triple and the segment, when
    the segment's sink has no row in the table."""
    if not is_sink_served(
        segment.sink_kind, segment.sink_key_dtype, segment.sink_orientation
    ):
        raise Error(
            String(LOWERING_SINK_UNSERVED) + ": " + unserved_sink_reason(segment)
        )


def admit_plan(segments: List[SegmentDescPod]) raises:
    """Admit every segment, in order; the first unserved triple raises."""
    for i in range(len(segments)):
        admit_segment(segments[i])
