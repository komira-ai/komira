# =============================================================================
# The scheduler over fake segments
# =============================================================================
#
# What these tests prove:
#
#   * Segments start in dependency order, lowest id first among the ready ones:
#     a diamond (0; 1 and 2 behind 0; 3 behind 1 and 2) starts 0, 1, 2, 3.
#   * A dependency on an independent edge is not waited for: a segment whose only
#     dependency is a later segment over E5 starts first, and over E3 starts
#     after it. The order is the same on every run.
#   * A segment's output reaches its dependent: a producer of twelve rows read
#     back in chunks of five by a counting consumer gives twelve. The producer's
#     output is taken by the consumer, so only the output no one took is
#     returned, by segment id.
#   * Two independent roots both return their outputs.
#   * A segment that fails ends the run: segments behind it and segments with a
#     later id that were ready do not start, and the error is the failing
#     segment's.
#   * A plan with an edge the driver has no policy for is refused before any
#     segment is built.
#   * A token cancelled before the run starts no segment.
#   * Progress: a run that finishes counts every segment done of every segment
#     (4 of 4 for the diamond, 0 of 0 before it starts); a cancel inside the
#     second of three segments leaves 1 of 3; a token cancelled before the run
#     leaves 0 of 1; a plan refused by the check counts nothing (0 of 0); and
#     two runs given handles on one counter sum into it (4 of 4 after two runs
#     of two segments, read through the other handle).
#   * A segment whose sink triple (kind, key type, orientation) has no row of
#     the sink capability table is refused with PHYSICAL_PLAN_SINK_UNSERVED,
#     naming the segment and the triple, before any segment is built and with
#     nothing counted: an unserved kind (SINK_SMJ_BUILD), a key type on a kind
#     served only without one (SINK_COLLECT with I64), an orientation a key
#     type is not served in (SINK_AGG, I64, DICT_ENCODED), and a tag with no
#     name (printed as its number). A plan with one segment for each row of
#     the table passes the check. A segment that breaks a structural rule as
#     well is refused for that rule first.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_api.token import CancellationToken
from physical_plan.physical_plan import (
    EDGE_E3_PUBLISH_WAIT,
    EDGE_E4_PARTITION_WISE,
    EDGE_E5_INDEPENDENT,
    KEY_DTYPE_COMPOSITE,
    KEY_DTYPE_DATE32,
    KEY_DTYPE_I64,
    KEY_DTYPE_NONE,
    KEY_DTYPE_STRING,
    SINK_AGG,
    SINK_ASOF_JOIN,
    SINK_COLLECT,
    SINK_HASH_BUILD,
    SINK_ORIENT_COLUMNAR,
    SINK_ORIENT_DICT_ENCODED,
    SINK_PARTITION_BY,
    SINK_PARTITION_TOPN,
    SINK_SMJ_BUILD,
    SINK_SORT,
    SINK_TOPN,
    SegmentDescPod,
)
from pipeline_exec.fake_builder import (
    FROM_CURSOR,
    FROM_DEP,
    TO_COUNT,
    FakeBuilder,
    FakeOpSpec,
    FakeScript,
    fake_desc,
)
from pipeline_exec.fake_dispatch import InlineDispatch
from pipeline_exec.fake_members import OP_CANCEL_AT
from pipeline_exec.fake_support import (
    SLOT_COMBINES,
    SLOT_CONSUMED_MORSELS,
    SLOT_CONSUMED_ROWS,
    SLOT_CURSOR,
    batch_values,
)
from pipeline_exec.plan_check import check_plan
from pipeline_exec.run_plan import run_plan
from pipeline_exec.run_progress import RunProgress


def _desc(id: Int, dep: Int = -1, tag: UInt8 = EDGE_E3_PUBLISH_WAIT) -> SegmentDescPod:
    var deps = List[Int]()
    var tags = List[UInt8]()
    if dep >= 0:
        deps.append(dep)
        tags.append(tag)
    return fake_desc(id, deps^, tags^)


def _desc_two(id: Int, a: Int, b: Int) -> SegmentDescPod:
    var deps = List[Int]()
    var tags = List[UInt8]()
    deps.append(a)
    deps.append(b)
    tags.append(EDGE_E3_PUBLISH_WAIT)
    tags.append(EDGE_E3_PUBLISH_WAIT)
    return fake_desc(id, deps^, tags^)


def _order_is(b: FakeBuilder, want: List[Int]) raises:
    assert_equal(len(b.built_order), len(want))
    for i in range(len(want)):
        assert_equal(b.built_order[i], want[i])


def test_a_diamond_starts_in_dependency_order() raises:
    var descs = List[SegmentDescPod]()
    descs.append(_desc(0))
    descs.append(_desc(1, 0))
    descs.append(_desc(2, 0))
    descs.append(_desc_two(3, 1, 2))
    var b = FakeBuilder()
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=4, rows=3))
    _ = b.add(FakeScript(FROM_DEP, rows=5, dep=0, to_kind=TO_COUNT))
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=1, rows=1))
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=2, rows=1))
    var d = InlineDispatch()
    var token = CancellationToken.new()
    _ = run_plan(descs, b, d, 2, token)
    _order_is(b, [0, 1, 2, 3])


def test_an_independent_edge_is_not_waited_for() raises:
    var free = List[SegmentDescPod]()
    free.append(_desc(0, 1, EDGE_E5_INDEPENDENT))
    free.append(_desc(1))
    var b1 = FakeBuilder()
    _ = b1.add(FakeScript(FROM_CURSOR, n_morsels=1, rows=1))
    _ = b1.add(FakeScript(FROM_CURSOR, n_morsels=1, rows=1))
    var d1 = InlineDispatch()
    _ = run_plan(free, b1, d1, 2, CancellationToken.new())
    _order_is(b1, [0, 1])

    var waits = List[SegmentDescPod]()
    waits.append(_desc(0, 1, EDGE_E3_PUBLISH_WAIT))
    waits.append(_desc(1))
    var b2 = FakeBuilder()
    _ = b2.add(FakeScript(FROM_CURSOR, n_morsels=1, rows=1))
    _ = b2.add(FakeScript(FROM_CURSOR, n_morsels=1, rows=1))
    var d2 = InlineDispatch()
    _ = run_plan(waits, b2, d2, 2, CancellationToken.new())
    _order_is(b2, [1, 0])


def test_a_segments_output_reaches_its_dependent() raises:
    var descs = List[SegmentDescPod]()
    descs.append(_desc(0))
    descs.append(_desc(1, 0))
    var b = FakeBuilder()
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=4, rows=3))
    _ = b.add(FakeScript(FROM_DEP, rows=5, dep=0, to_kind=TO_COUNT))
    var d = InlineDispatch()
    var out = run_plan(descs, b, d, 3, CancellationToken.new())
    assert_false(out.has(0))
    assert_true(out.has(1))
    var counted = batch_values(out.take(1))
    assert_equal(len(counted), 1)
    assert_equal(counted[0], Int64(12))
    # The consumer read the producer's rows in chunks of five: 5, 5, 2.
    assert_equal(b.tally(1).get(SLOT_CONSUMED_MORSELS), 3)
    assert_equal(b.tally(1).get(SLOT_CONSUMED_ROWS), 12)
    assert_equal(b.tally(1).get(SLOT_COMBINES), 1)


def test_independent_roots_both_return_their_outputs() raises:
    var descs = List[SegmentDescPod]()
    descs.append(_desc(0))
    descs.append(_desc(1))
    var b = FakeBuilder()
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=2, rows=2))
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=3, rows=1))
    var d = InlineDispatch()
    var out = run_plan(descs, b, d, 2, CancellationToken.new())
    assert_equal(len(batch_values(out.take(0))), 4)
    assert_equal(len(batch_values(out.take(1))), 3)
    assert_false(out.has(0))
    try:
        _ = out.take(0)
        assert_true(False, "an output taken twice must be refused")
    except e:
        assert_true("no output of segment 0" in String(e), String(e))


def test_a_failing_segment_ends_the_run() raises:
    var descs = List[SegmentDescPod]()
    descs.append(_desc(0))
    descs.append(_desc(1, 0))
    descs.append(_desc(2))
    var b = FakeBuilder()
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=4, rows=2, fail_at_claim=1))
    _ = b.add(FakeScript(FROM_DEP, rows=5, dep=0, to_kind=TO_COUNT))
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=1, rows=1))
    var d = InlineDispatch()
    try:
        _ = run_plan(descs, b, d, 2, CancellationToken.new())
        assert_true(False, "the plan must fail")
    except e:
        assert_true("fake source failed at claim 1" in String(e), String(e))
    _order_is(b, [0])
    assert_equal(b.tally(1).get(SLOT_CURSOR), 0)
    assert_equal(b.tally(2).get(SLOT_CURSOR), 0)


def test_a_plan_with_no_policy_for_an_edge_builds_nothing() raises:
    var descs = List[SegmentDescPod]()
    descs.append(_desc(0))
    descs.append(_desc(1, 0, EDGE_E4_PARTITION_WISE))
    var b = FakeBuilder()
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=1, rows=1))
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=1, rows=1))
    var d = InlineDispatch()
    try:
        _ = run_plan(descs, b, d, 2, CancellationToken.new())
        assert_true(False, "the plan must be refused")
    except e:
        assert_true("E4_PARTITION_WISE" in String(e), String(e))
    _order_is(b, List[Int]())


def test_a_token_cancelled_before_the_run_starts_no_segment() raises:
    var descs = List[SegmentDescPod]()
    descs.append(_desc(0))
    var b = FakeBuilder()
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=1, rows=1))
    var token = CancellationToken.new()
    token.cancel(String("stop"))
    var d = InlineDispatch()
    try:
        _ = run_plan(descs, b, d, 2, token)
        assert_true(False, "the plan must be cancelled")
    except e:
        assert_true("the query was cancelled: stop" in String(e), String(e))
    _order_is(b, List[Int]())


def _progress_is(p: RunProgress, done: Int, total: Int) raises:
    var s = p.snapshot()
    assert_equal(s.done, done)
    assert_equal(s.total, total)


def test_a_finished_run_counts_every_segment_done() raises:
    var descs = List[SegmentDescPod]()
    descs.append(_desc(0))
    descs.append(_desc(1, 0))
    descs.append(_desc(2, 0))
    descs.append(_desc_two(3, 1, 2))
    var b = FakeBuilder()
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=4, rows=3))
    _ = b.add(FakeScript(FROM_DEP, rows=5, dep=0, to_kind=TO_COUNT))
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=1, rows=1))
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=2, rows=1))
    var d = InlineDispatch()
    var progress = RunProgress()
    _progress_is(progress, 0, 0)
    _ = run_plan(descs, b, d, 2, CancellationToken.new(), progress)
    _progress_is(progress, 4, 4)


def test_a_cancel_inside_a_segment_leaves_the_rest_not_done() raises:
    var descs = List[SegmentDescPod]()
    descs.append(_desc(0))
    descs.append(_desc(1))
    descs.append(_desc(2))
    var ops = List[FakeOpSpec]()
    ops.append(FakeOpSpec(OP_CANCEL_AT, 1))
    var b = FakeBuilder()
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=2, rows=1))
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=2, rows=1, ops=ops^))
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=2, rows=1))
    var token = CancellationToken.new()
    b.cancel_token = Optional[CancellationToken](token.clone())
    var d = InlineDispatch()
    var progress = RunProgress()
    try:
        _ = run_plan(descs, b, d, 1, token, progress)
        assert_true(False, "the plan must be cancelled")
    except e:
        assert_true(
            "the query was cancelled: fake operator cancelled" in String(e),
            String(e),
        )
    _order_is(b, [0, 1])
    _progress_is(progress, 1, 3)


def test_a_token_cancelled_before_the_run_counts_nothing_done() raises:
    var descs = List[SegmentDescPod]()
    descs.append(_desc(0))
    var b = FakeBuilder()
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=1, rows=1))
    var token = CancellationToken.new()
    token.cancel(String("stop"))
    var d = InlineDispatch()
    var progress = RunProgress()
    try:
        _ = run_plan(descs, b, d, 2, token, progress)
        assert_true(False, "the plan must be cancelled")
    except e:
        assert_true("the query was cancelled: stop" in String(e), String(e))
    _progress_is(progress, 0, 1)


def test_a_refused_plan_counts_nothing() raises:
    var descs = List[SegmentDescPod]()
    descs.append(_desc(0))
    descs.append(_desc(1, 0, EDGE_E4_PARTITION_WISE))
    var b = FakeBuilder()
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=1, rows=1))
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=1, rows=1))
    var d = InlineDispatch()
    var progress = RunProgress()
    try:
        _ = run_plan(descs, b, d, 2, CancellationToken.new(), progress)
        assert_true(False, "the plan must be refused")
    except e:
        assert_true("E4_PARTITION_WISE" in String(e), String(e))
    _progress_is(progress, 0, 0)


def test_runs_given_one_counter_sum_into_it() raises:
    var progress = RunProgress()
    var other = progress.share()
    for _ in range(2):
        var descs = List[SegmentDescPod]()
        descs.append(_desc(0))
        descs.append(_desc(1, 0))
        var b = FakeBuilder()
        _ = b.add(FakeScript(FROM_CURSOR, n_morsels=2, rows=1))
        _ = b.add(FakeScript(FROM_DEP, rows=5, dep=0, to_kind=TO_COUNT))
        var d = InlineDispatch()
        _ = run_plan(descs, b, d, 2, CancellationToken.new(), progress)
    _progress_is(other, 4, 4)


# ---------------------------------------------------------------------------
# The sink capability table, checked before any segment is built
# ---------------------------------------------------------------------------


def _with_sink(
    var desc: SegmentDescPod, kind: UInt8, key: UInt8, orientation: UInt8
) -> SegmentDescPod:
    desc.sink_kind = kind
    desc.sink_key_dtype = key
    desc.sink_orientation = orientation
    return desc^


def _unserved(segment: Int, triple: String) -> String:
    return (
        "PHYSICAL_PLAN_SINK_UNSERVED: segment "
        + String(segment)
        + " ends in "
        + triple
        + ", which no row of the sink capability table serves"
    )


def _refusal_of(ref descs: List[SegmentDescPod]) -> String:
    try:
        check_plan(descs)
    except e:
        return String(e)
    return String("(no refusal)")


def test_an_unserved_sink_is_refused_by_name_before_any_segment_is_built() raises:
    var descs = List[SegmentDescPod]()
    descs.append(_desc(0))
    descs.append(
        _with_sink(_desc(1, 0), SINK_SMJ_BUILD, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR)
    )
    var b = FakeBuilder()
    _ = b.add(FakeScript(FROM_CURSOR, n_morsels=1, rows=1))
    _ = b.add(FakeScript(FROM_DEP, rows=5, dep=0, to_kind=TO_COUNT))
    var d = InlineDispatch()
    var progress = RunProgress()
    var message = String("(no refusal)")
    try:
        _ = run_plan(descs, b, d, 2, CancellationToken.new(), progress)
    except e:
        message = String(e)
    assert_equal(message, _unserved(1, "(SINK_SMJ_BUILD, NONE, COLUMNAR)"))
    _order_is(b, List[Int]())
    _progress_is(progress, 0, 0)


def test_a_key_type_or_orientation_the_kind_is_not_served_in_is_refused() raises:
    var collect_with_key = List[SegmentDescPod]()
    collect_with_key.append(
        _with_sink(_desc(0), SINK_COLLECT, KEY_DTYPE_I64, SINK_ORIENT_COLUMNAR)
    )
    assert_equal(
        _refusal_of(collect_with_key),
        _unserved(0, "(SINK_COLLECT, I64, COLUMNAR)"),
    )

    var dict_i64 = List[SegmentDescPod]()
    dict_i64.append(_desc(0))
    dict_i64.append(_desc(1, 0))
    dict_i64.append(
        _with_sink(_desc(2, 1), SINK_AGG, KEY_DTYPE_I64, SINK_ORIENT_DICT_ENCODED)
    )
    assert_equal(
        _refusal_of(dict_i64), _unserved(2, "(SINK_AGG, I64, DICT_ENCODED)")
    )

    var unnamed = List[SegmentDescPod]()
    unnamed.append(_with_sink(_desc(0), UInt8(200), UInt8(99), UInt8(7)))
    assert_equal(
        _refusal_of(unnamed), _unserved(0, "(SINK_200, KEY_99, ORIENT_7)")
    )


def _append(
    mut descs: List[SegmentDescPod], kind: UInt8, key: UInt8, orientation: UInt8
):
    descs.append(_with_sink(_desc(len(descs)), kind, key, orientation))


def test_a_plan_of_every_served_triple_passes_the_check() raises:
    var descs = List[SegmentDescPod]()
    _append(descs, SINK_AGG, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR)
    _append(descs, SINK_AGG, KEY_DTYPE_I64, SINK_ORIENT_COLUMNAR)
    _append(descs, SINK_AGG, KEY_DTYPE_STRING, SINK_ORIENT_DICT_ENCODED)
    _append(descs, SINK_AGG, KEY_DTYPE_STRING, SINK_ORIENT_COLUMNAR)
    _append(descs, SINK_AGG, KEY_DTYPE_DATE32, SINK_ORIENT_COLUMNAR)
    _append(descs, SINK_AGG, KEY_DTYPE_COMPOSITE, SINK_ORIENT_COLUMNAR)
    _append(descs, SINK_SORT, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR)
    _append(descs, SINK_TOPN, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR)
    _append(descs, SINK_PARTITION_BY, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR)
    _append(descs, SINK_PARTITION_TOPN, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR)
    _append(descs, SINK_COLLECT, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR)
    _append(descs, SINK_HASH_BUILD, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR)
    _append(descs, SINK_ASOF_JOIN, KEY_DTYPE_NONE, SINK_ORIENT_COLUMNAR)
    assert_equal(_refusal_of(descs), "(no refusal)")


def test_a_structural_fault_is_named_before_an_unserved_sink() raises:
    var descs = List[SegmentDescPod]()
    descs.append(_desc(0))
    descs.append(
        _with_sink(
            _desc(1, 0, EDGE_E4_PARTITION_WISE),
            SINK_SMJ_BUILD,
            KEY_DTYPE_NONE,
            SINK_ORIENT_COLUMNAR,
        )
    )
    var message = _refusal_of(descs)
    assert_true("E4_PARTITION_WISE" in message, message)
    assert_false("PHYSICAL_PLAN_SINK_UNSERVED" in message, message)


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_diamond_starts_in_dependency_order]()
    suite.test[test_an_independent_edge_is_not_waited_for]()
    suite.test[test_a_segments_output_reaches_its_dependent]()
    suite.test[test_independent_roots_both_return_their_outputs]()
    suite.test[test_a_failing_segment_ends_the_run]()
    suite.test[test_a_plan_with_no_policy_for_an_edge_builds_nothing]()
    suite.test[test_a_token_cancelled_before_the_run_starts_no_segment]()
    suite.test[test_a_finished_run_counts_every_segment_done]()
    suite.test[test_a_cancel_inside_a_segment_leaves_the_rest_not_done]()
    suite.test[test_a_token_cancelled_before_the_run_counts_nothing_done]()
    suite.test[test_a_refused_plan_counts_nothing]()
    suite.test[test_runs_given_one_counter_sum_into_it]()
    suite.test[test_an_unserved_sink_is_refused_by_name_before_any_segment_is_built]()
    suite.test[test_a_key_type_or_orientation_the_kind_is_not_served_in_is_refused]()
    suite.test[test_a_plan_of_every_served_triple_passes_the_check]()
    suite.test[test_a_structural_fault_is_named_before_an_unserved_sink]()
    suite^.run()
