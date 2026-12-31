# =============================================================================
# Behaviour tests for _ParallelWork[origin]: per-worker slot count, default
# empty slots, installing views and reading them back by worker index, and
# disjointness of the installed partitions.
# =============================================================================

from std.testing import TestSuite, assert_equal

from byte_buffer.byte_view import ByteView
from arrow.parallel_work import _ParallelWork, _MAX_PARTITIONS


def _view[o: Origin[mut=False]](raw: Span[UInt8, o]) -> ByteView[o]:
    """A view over all of `raw` under the span's origin."""
    # SAFETY: the pointer is derived from `raw` (origin `o`) and the length is
    # `len(raw)`, so the view can neither outlive nor overrun the span.
    return ByteView[o](raw.unsafe_ptr(), len(raw))


def _bytes(n: Int) -> List[UInt8]:
    """The bytes 1, 2, ..., n."""
    var out = List[UInt8]()
    for i in range(n):
        out.append(UInt8(i + 1))
    return out^


def _check_len[o: Origin[mut=False]](raw: Span[UInt8, o], n: Int) raises:
    var work = _ParallelWork[o](n)
    assert_equal(work.len(), n)
    assert_equal(work.__len__(), n)


def _check_unset[o: Origin[mut=False]](raw: Span[UInt8, o]) raises:
    var work = _ParallelWork[o](3)
    assert_equal(work.view_for(0).len(), 0)
    assert_equal(work.view_for(2).len(), 0)


def _check_round_trip[o: Origin[mut=False]](raw: Span[UInt8, o]) raises:
    var whole = _view(raw)
    var work = _ParallelWork[o](2)
    work._set_view_at(1, whole.sub(3, 4))
    var v = work.view_for(1)
    assert_equal(v.len(), 4)
    assert_equal(Int(v.read_u8_at(0)), 4)
    assert_equal(Int(v.read_u8_at(3)), 7)
    assert_equal(work.view_for(0).len(), 0)


def _check_overwrite[o: Origin[mut=False]](raw: Span[UInt8, o]) raises:
    var whole = _view(raw)
    var work = _ParallelWork[o](1)
    work._set_view_at(0, whole.sub(0, 2))
    work._set_view_at(0, whole.sub(4, 2))
    var v = work.view_for(0)
    assert_equal(v.len(), 2)
    assert_equal(Int(v.read_u8_at(0)), 5)


def _check_partitions[
    o: Origin[mut=False]
](raw: Span[UInt8, o], n_workers: Int, each: Int) raises:
    """Carve `raw` into `n_workers` slices of `each` bytes and read each back."""
    var whole = _view(raw)
    var work = _ParallelWork[o](n_workers)
    assert_equal(work.len(), n_workers)
    for w in range(n_workers):
        work._set_view_at(w, whole.sub(w * each, each))
    for w in range(n_workers):
        var v = work.view_for(w)
        assert_equal(v.len(), each)
        for k in range(each):
            assert_equal(Int(v.read_u8_at(k)), w * each + k + 1)


def test_len_reports_requested_slot_count() raises:
    """len() and __len__ both return the n given at construction."""
    var data = _bytes(4)
    _check_len(Span(data), 5)


def test_zero_workers_has_zero_len() raises:
    """n == 0 is a valid empty work set."""
    var data = _bytes(1)
    _check_len(Span(data), 0)


def test_max_partitions_workers_accepted() raises:
    """n == _MAX_PARTITIONS (64) is the upper boundary and is accepted."""
    assert_equal(_MAX_PARTITIONS, 64)
    var data = _bytes(1)
    _check_len(Span(data), _MAX_PARTITIONS)


def test_unset_slot_is_empty_view() raises:
    """A slot never installed reads back as an empty view."""
    var data = _bytes(4)
    _check_unset(Span(data))


def test_set_then_view_for_round_trips() raises:
    """An installed view comes back from view_for with its bytes and length."""
    var data = _bytes(8)
    _check_round_trip(Span(data))


def test_set_view_overwrites_previous_slot() raises:
    """Installing a second view into the same slot replaces the first."""
    var data = _bytes(6)
    _check_overwrite(Span(data))


def test_disjoint_partitions_each_worker_sees_its_range() raises:
    """Each worker index reads exactly its own contiguous byte range."""
    var data = _bytes(12)
    _check_partitions(Span(data), 4, 3)


def test_single_worker_owns_whole_range() raises:
    """One worker holding the whole buffer sees every byte, last index included."""
    var data = _bytes(5)
    _check_partitions(Span(data), 1, 5)


def test_last_slot_of_full_set() raises:
    """The last slot (index n - 1) of a set of _MAX_PARTITIONS is addressable."""
    var data = _bytes(_MAX_PARTITIONS)
    _check_partitions(Span(data), _MAX_PARTITIONS, 1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
