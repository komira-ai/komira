# =============================================================================
# _ParallelWork: one byte view per worker slot.
#
# Holds: a new set reports the requested number of slots through both len()
# and __len__; a slot that was never set is an empty view; a view installed
# in a slot is returned for that slot only, with its length and bytes; the
# slots of one buffer stay disjoint; a set of zero slots is empty; the cap
# of 64 slots is usable.
# =============================================================================

from std.testing import TestSuite, assert_equal

from byte_buffer.owned_aligned_buffer import OwnedAlignedBuffer

from arrow.parallel_work import _ParallelWork


def _filled(n: Int) -> OwnedAlignedBuffer:
    var buf = OwnedAlignedBuffer(n)
    buf.set_length(Int64(n))
    for i in range(n):
        buf.write_u8_at(i, UInt8(i))
    return buf^


def test_new_set_reports_its_slot_count() raises:
    var buf = _filled(8)
    _new_set_reports_its_slot_count_over(buf)


def _new_set_reports_its_slot_count_over(buf: OwnedAlignedBuffer) raises:
    """The checks of `test_new_set_reports_its_slot_count`, over `buf` borrowed read-only, so its
    views carry an immutable origin, as a dispatch's partition views do."""
    var v = buf.view_ro()
    var work = _ParallelWork[type_of(v).origin](3)
    assert_equal(work.len(), 3)
    assert_equal(work.__len__(), 3)


def test_zero_slots_is_empty() raises:
    var buf = _filled(8)
    _zero_slots_is_empty_over(buf)


def _zero_slots_is_empty_over(buf: OwnedAlignedBuffer) raises:
    """The checks of `test_zero_slots_is_empty`, over `buf` borrowed read-only, so its
    views carry an immutable origin, as a dispatch's partition views do."""
    var v = buf.view_ro()
    var work = _ParallelWork[type_of(v).origin](0)
    assert_equal(work.len(), 0)


def test_unset_slot_is_an_empty_view() raises:
    var buf = _filled(8)
    _unset_slot_is_an_empty_view_over(buf)


def _unset_slot_is_an_empty_view_over(buf: OwnedAlignedBuffer) raises:
    """The checks of `test_unset_slot_is_an_empty_view`, over `buf` borrowed read-only, so its
    views carry an immutable origin, as a dispatch's partition views do."""
    var v = buf.view_ro()
    var work = _ParallelWork[type_of(v).origin](2)
    assert_equal(work.view_for(0).len(), 0)
    assert_equal(work.view_for(1).len(), 0)


def test_each_slot_returns_the_view_installed_in_it() raises:
    var buf = _filled(12)
    _each_slot_returns_the_view_installed_in_it_over(buf)


def _each_slot_returns_the_view_installed_in_it_over(buf: OwnedAlignedBuffer) raises:
    """The checks of `test_each_slot_returns_the_view_installed_in_it`, over `buf` borrowed read-only, so its
    views carry an immutable origin, as a dispatch's partition views do."""
    var whole = buf.view_ro()
    var work = _ParallelWork[type_of(whole).origin](3)
    work._set_view_at(0, whole.sub(0, 4))
    work._set_view_at(1, whole.sub(4, 5))
    work._set_view_at(2, whole.sub(9, 3))
    assert_equal(work.view_for(0).len(), 4)
    assert_equal(work.view_for(1).len(), 5)
    assert_equal(work.view_for(2).len(), 3)
    assert_equal(work.view_for(0).read_u8_at(0), UInt8(0))
    assert_equal(work.view_for(1).read_u8_at(0), UInt8(4))
    assert_equal(work.view_for(1).read_u8_at(4), UInt8(8))
    assert_equal(work.view_for(2).read_u8_at(2), UInt8(11))


def test_setting_one_slot_leaves_the_others_untouched() raises:
    var buf = _filled(8)
    _setting_one_slot_leaves_the_others_untouched_over(buf)


def _setting_one_slot_leaves_the_others_untouched_over(buf: OwnedAlignedBuffer) raises:
    """The checks of `test_setting_one_slot_leaves_the_others_untouched`, over `buf` borrowed read-only, so its
    views carry an immutable origin, as a dispatch's partition views do."""
    var whole = buf.view_ro()
    var work = _ParallelWork[type_of(whole).origin](3)
    work._set_view_at(1, whole.sub(2, 6))
    assert_equal(work.view_for(0).len(), 0)
    assert_equal(work.view_for(1).len(), 6)
    assert_equal(work.view_for(2).len(), 0)


def test_replacing_a_slot_returns_the_newer_view() raises:
    var buf = _filled(8)
    _replacing_a_slot_returns_the_newer_view_over(buf)


def _replacing_a_slot_returns_the_newer_view_over(buf: OwnedAlignedBuffer) raises:
    """The checks of `test_replacing_a_slot_returns_the_newer_view`, over `buf` borrowed read-only, so its
    views carry an immutable origin, as a dispatch's partition views do."""
    var whole = buf.view_ro()
    var work = _ParallelWork[type_of(whole).origin](1)
    work._set_view_at(0, whole.sub(0, 2))
    work._set_view_at(0, whole.sub(6, 2))
    assert_equal(work.view_for(0).len(), 2)
    assert_equal(work.view_for(0).read_u8_at(0), UInt8(6))


def test_last_of_the_sixty_four_slots_is_usable() raises:
    var buf = _filled(64)
    _last_of_the_sixty_four_slots_is_usable_over(buf)


def _last_of_the_sixty_four_slots_is_usable_over(buf: OwnedAlignedBuffer) raises:
    """The checks of `test_last_of_the_sixty_four_slots_is_usable`, over `buf` borrowed read-only, so its
    views carry an immutable origin, as a dispatch's partition views do."""
    var whole = buf.view_ro()
    var work = _ParallelWork[type_of(whole).origin](64)
    assert_equal(work.len(), 64)
    for w in range(64):
        work._set_view_at(w, whole.sub(w, 1))
    assert_equal(work.view_for(63).read_u8_at(0), UInt8(63))
    assert_equal(work.view_for(0).read_u8_at(0), UInt8(0))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
