# =============================================================================
# run_lowered_plan_with: the checks a hand-made plan meets before any segment
# =============================================================================
#
# A `LoweredPlan` built by hand, not by `lower`, is checked whole before the
# first segment runs. Each plan here is a generated series of the integers 1
# to 3 (segment 0) and segments that read it, all ending in a collect sink.
# "Before any segment runs" is read off the run's progress: the driver counts
# a plan's segments once it starts, so a refused plan leaves 0 of 0.
#
# What each test proves:
#   * test_a_well_formed_hand_made_plan_runs: the series read by a second
#     segment, whose output is the result, gives 1, 2 and 3 and counts 2 of 2
#     segments. Every refusal below breaks one thing of this plan.
#   * test_an_unserved_sink_is_refused_before_any_segment_runs: the reading
#     segment ends in SINK_SMJ_BUILD, which no row of the sink capability
#     table serves: PHYSICAL_PLAN_SINK_UNSERVED naming the segment and the
#     triple, by exact message.
#   * test_a_result_outside_the_plan_is_refused_before_any_segment_runs: a
#     result id one past the last segment, a negative one, and any id of a
#     plan of no segment: PHYSICAL_PLAN_RESULT_NOT_ROOT naming the id and the
#     plan's size.
#   * test_a_stray_root_is_refused_before_any_segment_runs: a second series
#     that no segment reads beside the result: PHYSICAL_PLAN_RESULT_NOT_ROOT
#     naming the stray segment and the result; with two strays, the first.
#   * test_a_result_another_segment_reads_is_refused_before_any_segment_runs:
#     the result is the series, which the second segment reads:
#     PHYSICAL_PLAN_RESULT_NOT_ROOT naming the result and its reader.
#   * test_the_result_is_checked_before_the_sinks: a plan with a stray root
#     and an unserved sink is refused for the root.
#   * test_a_dependency_outside_the_plan_is_named_by_the_plan_check: a reader
#     that also lists segment 5 of a plan of two passes the root check (a
#     dependency outside the plan is not its to name) and is refused by
#     `check_plan`, naming the segment and the dependency, before any segment
#     runs.

from std.testing import TestSuite, assert_equal

from containers.slab import Slab
from lowering.lowered_plan import LoweredPlan, ParamTable
from physical_plan.physical_plan import (
    EDGE_E3_PUBLISH_WAIT,
    KEY_DTYPE_NONE,
    SINK_ORIENT_COLUMNAR,
    SINK_SMJ_BUILD,
    SegmentDescPod,
    SourceSpecPod,
)
from pipeline_exec.plan_harness import (
    generate_series_segment,
    int64_column,
    output_segment,
)
from pipeline_exec.source_parquet import LocalOnlyScanFs
from scan_source.series_scan import SeriesSpec
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_execute import run_lowered_plan_with
from sdk_exec.engine_options import EngineOptions
from sdk_exec.run_control import RunControl


def _series(seg_id: Int) -> SegmentDescPod:
    """Segment `seg_id`: the integers 1 to 3 in a column `n`, collected."""
    return generate_series_segment(
        seg_id,
        SourceSpecPod.generate_series(
            SeriesSpec(String("n"), False, 1, 3, 1, 0, True)
        ),
    )


def _series_and_reader() -> List[SegmentDescPod]:
    """Segment 0 the series, segment 1 reading its output."""
    var segments = List[SegmentDescPod]()
    segments.append(_series(0))
    segments.append(output_segment(1, 0))
    return segments^


def _refusal(
    mut ctx: EngineContext, var segments: List[SegmentDescPod], result: Int
) raises -> String:
    """The run's refusal, after asserting that no segment was counted."""
    var control = RunControl()
    var message = String("(no refusal)")
    try:
        _ = run_lowered_plan_with(
            ctx,
            LoweredPlan(segments^, ParamTable(), result),
            LocalOnlyScanFs(),
            control,
        )
    except e:
        message = String(e)
    var progress = control.snapshot()
    assert_equal(progress.total, 0, "a segment was counted: " + message)
    assert_equal(progress.done, 0, "a segment finished: " + message)
    return message^


def _not_root(why: String) -> String:
    return String("PHYSICAL_PLAN_RESULT_NOT_ROOT: ") + why


def test_a_well_formed_hand_made_plan_runs() raises:
    var ctx = EngineContext(EngineOptions(worker_count=2))
    var control = RunControl()
    var batch = run_lowered_plan_with(
        ctx,
        LoweredPlan(_series_and_reader(), ParamTable(), 1),
        LocalOnlyScanFs(),
        control,
    )
    var values = int64_column(batch, 0)
    assert_equal(len(values), 3)
    assert_equal(values[0], 1)
    assert_equal(values[1], 2)
    assert_equal(values[2], 3)
    var progress = control.snapshot()
    assert_equal(progress.done, 2)
    assert_equal(progress.total, 2)


def test_an_unserved_sink_is_refused_before_any_segment_runs() raises:
    var ctx = EngineContext(EngineOptions(worker_count=2))
    var segments = _series_and_reader()
    segments[1].sink_kind = SINK_SMJ_BUILD
    segments[1].sink_key_dtype = KEY_DTYPE_NONE
    segments[1].sink_orientation = SINK_ORIENT_COLUMNAR
    assert_equal(
        _refusal(ctx, segments^, 1),
        "PHYSICAL_PLAN_SINK_UNSERVED: segment 1 ends in (SINK_SMJ_BUILD, NONE,"
        " COLUMNAR), which no row of the sink capability table serves",
    )


def test_a_result_outside_the_plan_is_refused_before_any_segment_runs() raises:
    var ctx = EngineContext(EngineOptions(worker_count=2))
    assert_equal(
        _refusal(ctx, _series_and_reader(), 2),
        _not_root("the result is segment 2, and the plan has 2 segments"),
    )
    assert_equal(
        _refusal(ctx, _series_and_reader(), -1),
        _not_root("the result is segment -1, and the plan has 2 segments"),
    )
    assert_equal(
        _refusal(ctx, List[SegmentDescPod](), 0),
        _not_root("the result is segment 0, and the plan has 0 segments"),
    )


def test_a_stray_root_is_refused_before_any_segment_runs() raises:
    var ctx = EngineContext(EngineOptions(worker_count=2))
    var one = _series_and_reader()
    one.append(_series(2))
    assert_equal(
        _refusal(ctx, one^, 1),
        _not_root(
            "segment 2 is read by no segment and is not the result (segment"
            " 1); the result must be the plan's only root"
        ),
    )

    var two = List[SegmentDescPod]()
    two.append(_series(0))
    two.append(_series(1))
    two.append(_series(2))
    two.append(output_segment(3, 2))
    assert_equal(
        _refusal(ctx, two^, 3),
        _not_root(
            "segment 0 is read by no segment and is not the result (segment"
            " 3); the result must be the plan's only root"
        ),
    )


def test_a_result_another_segment_reads_is_refused_before_any_segment_runs() raises:
    var ctx = EngineContext(EngineOptions(worker_count=2))
    assert_equal(
        _refusal(ctx, _series_and_reader(), 0),
        _not_root(
            "the result, segment 0, is read by segment 1; the result must be"
            " the plan's only root"
        ),
    )


def test_the_result_is_checked_before_the_sinks() raises:
    var ctx = EngineContext(EngineOptions(worker_count=2))
    var segments = _series_and_reader()
    segments[1].sink_kind = SINK_SMJ_BUILD
    segments.append(_series(2))
    assert_equal(
        _refusal(ctx, segments^, 1),
        _not_root(
            "segment 2 is read by no segment and is not the result (segment"
            " 1); the result must be the plan's only root"
        ),
    )


def test_a_dependency_outside_the_plan_is_named_by_the_plan_check() raises:
    var ctx = EngineContext(EngineOptions(worker_count=2))
    var segments = _series_and_reader()
    segments[1].deps.append(5)
    segments[1].edge_tags.append(EDGE_E3_PUBLISH_WAIT)
    assert_equal(
        _refusal(ctx, segments^, 1),
        "pipeline_exec: segment 1 depends on segment 5, which is not in the"
        " plan",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
