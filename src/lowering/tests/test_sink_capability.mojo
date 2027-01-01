# =============================================================================
# test_sink_capability: lowering's admission of the sinks it cut
# =============================================================================
#
# The table is `physical_plan.sink_capability`, whose own tests state its rows.
# These tests state that admission passes a served segment and names the
# segment and the triple it refuses with LOWERING_SINK_UNSERVED, and that
# admitting a plan stops at its first unserved segment.
# =============================================================================

from std.testing import TestSuite, assert_true

from containers.slab import Slab
from lowering.lowered_plan import LOWERING_SINK_UNSERVED
from lowering.sink_capability import admit_plan, admit_segment
from physical_plan.physical_plan import (
    SegmentDescPod,
    SourceSpecPod,
    MorselOp,
    SINK_AGG,
    SINK_SORT,
    SINK_TOPN,
    SINK_SMJ_BUILD,
    SINK_PARTITION_TOPN,
    SINK_ORIENT_COLUMNAR,
    SINK_ORIENT_DICT_ENCODED,
    KEY_DTYPE_NONE,
    KEY_DTYPE_STRING,
)


def _segment(
    seg_id: Int, sink_kind: UInt8, key: UInt8, orientation: UInt8
) -> SegmentDescPod:
    return SegmentDescPod(
        seg_id,
        UInt8(2),
        SourceSpecPod.from_sink_output(0),
        Slab[MorselOp](),
        sink_kind,
        key,
        orientation,
        -1,
        seg_id,
        List[Int](),
        List[UInt8](),
    )


def test_admission_passes_a_served_segment_and_names_an_unserved_one() raises:
    admit_segment(_segment(0, SINK_AGG, KEY_DTYPE_STRING, SINK_ORIENT_DICT_ENCODED))
    var message = String()
    try:
        admit_segment(_segment(4, SINK_SMJ_BUILD, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR))
    except e:
        message = String(e)
    assert_true(message.startswith(String(LOWERING_SINK_UNSERVED) + ": segment 4 "), message)
    assert_true("(SINK_SMJ_BUILD, NONE, COLUMNAR)" in message, message)


def test_admitting_a_plan_stops_at_the_first_unserved_segment() raises:
    var ok = List[SegmentDescPod]()
    ok.append(_segment(0, SINK_AGG, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR))
    ok.append(_segment(1, SINK_SORT, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR))
    ok.append(_segment(2, SINK_TOPN, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR))
    ok.append(_segment(3, SINK_PARTITION_TOPN, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR))
    admit_plan(ok)

    var mixed = List[SegmentDescPod]()
    mixed.append(_segment(0, SINK_AGG, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR))
    mixed.append(_segment(1, SINK_SMJ_BUILD, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR))
    mixed.append(_segment(2, SINK_TOPN, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR))
    var message = String()
    try:
        admit_plan(mixed)
    except e:
        message = String(e)
    assert_true(": segment 1 " in message, message)
    assert_true("(SINK_SMJ_BUILD, NONE, COLUMNAR)" in message, message)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
