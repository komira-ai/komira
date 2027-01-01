# =============================================================================
# test_result_root: the result segment is in the plan and is its only root
# =============================================================================
#
# Plans here are descriptors only: what `check_result_root` reads is the
# segment count and each segment's dependencies. What each test proves:
#   * test_a_chain_a_diamond_and_a_join_pass: a plan whose every segment but
#     the result is read by another passes, for a chain, a diamond whose two
#     middles read one source, and two sources read by one segment.
#   * test_a_result_outside_the_plan_is_refused: one past the last segment, a
#     negative id, and any id of a plan of no segment, by exact message.
#   * test_a_result_another_segment_reads_is_refused: the first reader is
#     named, by exact message.
#   * test_a_root_that_is_not_the_result_is_refused: the lowest such segment
#     is named beside the result, by exact message; a plan whose result is
#     read is refused for that first.
#   * test_a_dependency_outside_the_plan_is_left_to_the_plan_check: a negative
#     dependency and one past the last segment are skipped, so the plan's
#     roots are judged by the dependencies inside it.

from std.testing import TestSuite, assert_equal

from containers.slab import Slab
from physical_plan.physical_plan import (
    EDGE_E3_PUBLISH_WAIT,
    KEY_DTYPE_NONE,
    MorselOp,
    SINK_COLLECT,
    SINK_ORIENT_COLUMNAR,
    SOURCE_SINK_OUTPUT,
    SegmentDescPod,
    SourceSpecPod,
)
from physical_plan.result_root import (
    PHYSICAL_PLAN_RESULT_NOT_ROOT,
    check_result_root,
)


def _seg(seg_id: Int, deps: List[Int]) -> SegmentDescPod:
    var tags = List[UInt8]()
    for _ in range(len(deps)):
        tags.append(EDGE_E3_PUBLISH_WAIT)
    return SegmentDescPod(
        seg_id,
        SOURCE_SINK_OUTPUT,
        SourceSpecPod(),
        Slab[MorselOp](),
        SINK_COLLECT,
        KEY_DTYPE_NONE,
        SINK_ORIENT_COLUMNAR,
        -1,
        seg_id,
        deps.copy(),
        tags^,
    )


def _refusal(ref segments: List[SegmentDescPod], result: Int) -> String:
    try:
        check_result_root(segments, result)
    except e:
        return String(e)
    return String("(no refusal)")


def _not_root(why: String) -> String:
    return String(PHYSICAL_PLAN_RESULT_NOT_ROOT) + ": " + why


def test_a_chain_a_diamond_and_a_join_pass() raises:
    var chain = List[SegmentDescPod]()
    chain.append(_seg(0, List[Int]()))
    chain.append(_seg(1, [0]))
    chain.append(_seg(2, [1]))
    assert_equal(_refusal(chain, 2), "(no refusal)")

    var diamond = List[SegmentDescPod]()
    diamond.append(_seg(0, List[Int]()))
    diamond.append(_seg(1, [0]))
    diamond.append(_seg(2, [0]))
    diamond.append(_seg(3, [1, 2]))
    assert_equal(_refusal(diamond, 3), "(no refusal)")

    var join = List[SegmentDescPod]()
    join.append(_seg(0, List[Int]()))
    join.append(_seg(1, List[Int]()))
    join.append(_seg(2, [0, 1]))
    assert_equal(_refusal(join, 2), "(no refusal)")

    var one = List[SegmentDescPod]()
    one.append(_seg(0, List[Int]()))
    assert_equal(_refusal(one, 0), "(no refusal)")


def test_a_result_outside_the_plan_is_refused() raises:
    var chain = List[SegmentDescPod]()
    chain.append(_seg(0, List[Int]()))
    chain.append(_seg(1, [0]))
    assert_equal(
        _refusal(chain, 2),
        _not_root("the result is segment 2, and the plan has 2 segments"),
    )
    assert_equal(
        _refusal(chain, -1),
        _not_root("the result is segment -1, and the plan has 2 segments"),
    )
    var empty = List[SegmentDescPod]()
    assert_equal(
        _refusal(empty, 0),
        _not_root("the result is segment 0, and the plan has 0 segments"),
    )


def test_a_result_another_segment_reads_is_refused() raises:
    var segments = List[SegmentDescPod]()
    segments.append(_seg(0, List[Int]()))
    segments.append(_seg(1, [0]))
    segments.append(_seg(2, [0]))
    assert_equal(
        _refusal(segments, 0),
        _not_root(
            "the result, segment 0, is read by segment 1; the result must be"
            " the plan's only root"
        ),
    )


def test_a_root_that_is_not_the_result_is_refused() raises:
    var segments = List[SegmentDescPod]()
    segments.append(_seg(0, List[Int]()))
    segments.append(_seg(1, List[Int]()))
    segments.append(_seg(2, List[Int]()))
    segments.append(_seg(3, [2]))
    assert_equal(
        _refusal(segments, 3),
        _not_root(
            "segment 0 is read by no segment and is not the result (segment"
            " 3); the result must be the plan's only root"
        ),
    )
    # Two roots: whichever is named the result, the other is refused.
    var two = List[SegmentDescPod]()
    two.append(_seg(0, List[Int]()))
    two.append(_seg(1, [0]))
    two.append(_seg(2, [0]))
    assert_equal(
        _refusal(two, 2),
        _not_root(
            "segment 1 is read by no segment and is not the result (segment"
            " 2); the result must be the plan's only root"
        ),
    )
    assert_equal(
        _refusal(two, 1),
        _not_root(
            "segment 2 is read by no segment and is not the result (segment"
            " 1); the result must be the plan's only root"
        ),
    )


def test_a_dependency_outside_the_plan_is_left_to_the_plan_check() raises:
    var segments = List[SegmentDescPod]()
    segments.append(_seg(0, List[Int]()))
    segments.append(_seg(1, [0, -1, 5]))
    assert_equal(_refusal(segments, 1), "(no refusal)")
    # The out-of-range dependencies do not make segment 0 read twice or
    # hide that segment 1 is a root beside a result of 0.
    assert_equal(
        _refusal(segments, 0),
        _not_root(
            "the result, segment 0, is read by segment 1; the result must be"
            " the plan's only root"
        ),
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
