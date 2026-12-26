# =============================================================================
# test_prefetch_source_ring.mojo
# =============================================================================
# Behaviour of async_rt.sources.prefetch_source:
#   * the per-storage-type depth defaults have their documented values
#   * PrefetchRing tracks in-flight op ids: depth, length, is_full, is_empty,
#     add_inflight, remove_inflight (swap-remove, False when absent),
#     op_ids_snapshot (a copy), clear
#   * prefetch_ring_try_pop_completion returns None when nothing is ready
#   * prefetch_ring_park_step_result builds a parked StepResult carrying every
#     in-flight op id
# =============================================================================

from std.testing import assert_equal, assert_true, assert_false, TestSuite

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.sources.prefetch_source import (
    PREFETCH_DEPTH_INMEMORY,
    PREFETCH_DEPTH_KAFKA,
    PREFETCH_DEPTH_NETWORKED_BLOCK,
    PREFETCH_DEPTH_OBJECT_STORE_METADATA,
    PREFETCH_DEPTH_S3_EXPRESS,
    PREFETCH_DEPTH_S3_STANDARD,
    PrefetchRing,
    prefetch_ring_park_step_result,
    prefetch_ring_try_pop_completion,
)


def test_depth_defaults_have_documented_values() raises:
    assert_equal(PREFETCH_DEPTH_INMEMORY, 1)
    assert_equal(PREFETCH_DEPTH_NETWORKED_BLOCK, 16)
    assert_equal(PREFETCH_DEPTH_KAFKA, 16)
    assert_equal(PREFETCH_DEPTH_S3_EXPRESS, 32)
    assert_equal(PREFETCH_DEPTH_S3_STANDARD, 64)
    assert_equal(PREFETCH_DEPTH_OBJECT_STORE_METADATA, 128)


def test_new_ring_is_empty_with_configured_depth() raises:
    var ring = PrefetchRing[NoopSink, Int](3)
    assert_equal(ring.depth(), 3)
    assert_equal(ring.in_flight_len(), 0)
    assert_true(ring.is_empty())
    assert_false(ring.is_full())


def test_ring_fills_to_depth() raises:
    var ring = PrefetchRing[NoopSink, Int](2)
    ring.add_inflight(Int64(10))
    assert_equal(ring.in_flight_len(), 1)
    assert_false(ring.is_empty())
    assert_false(ring.is_full())
    ring.add_inflight(Int64(11))
    assert_equal(ring.in_flight_len(), 2)
    assert_true(ring.is_full())


def test_remove_inflight_swaps_last_into_hole() raises:
    var ring = PrefetchRing[NoopSink, Int](4)
    ring.add_inflight(Int64(1))
    ring.add_inflight(Int64(2))
    ring.add_inflight(Int64(3))
    assert_true(ring.remove_inflight(Int64(1)))
    var ids = ring.op_ids_snapshot()
    assert_equal(len(ids), 2)
    assert_equal(Int(ids[0]), 3)
    assert_equal(Int(ids[1]), 2)


def test_remove_inflight_last_element() raises:
    var ring = PrefetchRing[NoopSink, Int](4)
    ring.add_inflight(Int64(1))
    ring.add_inflight(Int64(2))
    assert_true(ring.remove_inflight(Int64(2)))
    var ids = ring.op_ids_snapshot()
    assert_equal(len(ids), 1)
    assert_equal(Int(ids[0]), 1)


def test_remove_inflight_missing_id_returns_false() raises:
    var ring = PrefetchRing[NoopSink, Int](4)
    assert_false(ring.remove_inflight(Int64(5)))
    ring.add_inflight(Int64(1))
    assert_false(ring.remove_inflight(Int64(5)))
    assert_equal(ring.in_flight_len(), 1)


def test_snapshot_is_a_copy() raises:
    var ring = PrefetchRing[NoopSink, Int](4)
    ring.add_inflight(Int64(7))
    var ids = ring.op_ids_snapshot()
    ids.append(Int64(99))
    assert_equal(ring.in_flight_len(), 1)
    assert_equal(len(ids), 2)


def test_clear_drops_all_in_flight() raises:
    var ring = PrefetchRing[NoopSink, Int](4)
    ring.add_inflight(Int64(1))
    ring.add_inflight(Int64(2))
    ring.clear()
    assert_true(ring.is_empty())
    assert_equal(len(ring.op_ids_snapshot()), 0)
    assert_equal(ring.depth(), 4)


def test_try_pop_completion_none_when_nothing_ready() raises:
    var ring = PrefetchRing[NoopSink, Int](4)
    ring.add_inflight(Int64(1))
    var reactor = Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK)
    var c = prefetch_ring_try_pop_completion(ring, reactor)
    assert_true(not c)
    # The ring is untouched: removal is the caller's job.
    assert_equal(ring.in_flight_len(), 1)
    _ = reactor^


def test_park_step_result_carries_every_in_flight_id() raises:
    var ring = PrefetchRing[NoopSink, Int](4)
    ring.add_inflight(Int64(4))
    ring.add_inflight(Int64(5))
    var sr = prefetch_ring_park_step_result(ring)
    assert_true(sr.is_parked())
    assert_equal(sr.op_ids_len(), 2)
    var ids = sr.op_ids()
    assert_equal(Int(ids[0]), 4)
    assert_equal(Int(ids[1]), 5)
    assert_equal(Int(sr.op_id()), 4)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
