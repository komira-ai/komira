# =============================================================================
# test_anonymous_map.mojo: AnonymousMap
# =============================================================================
#
# A new mapping is exactly the size asked for and reads zeros; what is
# written reads back; two mappings do not share bytes; a moved mapping keeps
# its bytes; dropping a map unmaps its whole length exactly once (the
# mapped total comes back to where it was); a size below 1 is refused
# before any call, and a size no address space holds is refused with the
# errno's name, by exact text.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from libc.anonymous_map import AnonymousMap


def _error_of_map(size: Int) -> String:
    try:
        _ = AnonymousMap(size)
    except e:
        return String(e)
    return String("no error")


def test_a_new_map_reads_zeros_and_has_its_size() raises:
    # Three pages and five bytes: not a whole number of pages.
    var size = 3 * 4096 + 5
    var m = AnonymousMap(size)
    assert_equal(m.size(), size)
    var view = m.bytes()
    assert_equal(len(view), size)
    for i in range(size):
        assert_equal(Int(view[i]), 0)


def test_written_bytes_read_back() raises:
    var m = AnonymousMap(8192)
    var view = m.bytes()
    for i in range(len(view)):
        view[i] = UInt8(i % 251)
    var again = m.bytes()
    for i in range(len(again)):
        assert_equal(Int(again[i]), i % 251)


def test_two_maps_do_not_share_bytes() raises:
    var a = AnonymousMap(4096)
    var b = AnonymousMap(4096)
    var va = a.bytes()
    for i in range(len(va)):
        va[i] = UInt8(0x5A)
    var vb = b.bytes()
    for i in range(len(vb)):
        assert_equal(Int(vb[i]), 0)


def test_a_moved_map_keeps_its_bytes() raises:
    var a = AnonymousMap(100)
    var va = a.bytes()
    va[99] = UInt8(7)
    var b = a^
    assert_equal(b.size(), 100)
    assert_equal(Int(b.bytes()[99]), 7)


def _mapped_while_alive(size: Int) raises -> Int:
    """Map `size` bytes, move the map once, and give the mapped total while
    it is alive; the map is dropped when this returns."""
    var m = AnonymousMap(size)
    var moved = m^
    var during = AnonymousMap.mapped_bytes()
    assert_equal(moved.size(), size)
    return during


def test_dropping_a_map_unmaps_its_whole_length_once() raises:
    var before = AnonymousMap.mapped_bytes()
    var size = 3 * 4096 + 5
    assert_equal(
        _mapped_while_alive(size),
        before + size,
        "a live map counts its whole size, once, also after a move",
    )
    assert_equal(
        AnonymousMap.mapped_bytes(),
        before,
        "the drop unmapped the whole length exactly once",
    )
    # A map that fails to map counts nothing.
    _ = _error_of_map(1 << 62)
    assert_equal(AnonymousMap.mapped_bytes(), before)


def test_a_size_below_one_is_refused() raises:
    assert_equal(
        _error_of_map(0), "AnonymousMap(0): the size must be at least 1 byte"
    )
    assert_equal(
        _error_of_map(-4096),
        "AnonymousMap(-4096): the size must be at least 1 byte",
    )


def test_a_size_no_address_space_holds_is_refused() raises:
    var message = _error_of_map(1 << 62)
    comptime if CompilationTarget.is_macos():
        # macOS may name the failure ENOMEM or EINVAL; the size and the
        # errno text are there either way.
        assert_true(
            message.startswith("AnonymousMap(4611686018427387904): E"),
            message,
        )
    else:
        assert_equal(
            message, "AnonymousMap(4611686018427387904): ENOMEM (errno 12)"
        )


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_new_map_reads_zeros_and_has_its_size]()
    suite.test[test_written_bytes_read_back]()
    suite.test[test_two_maps_do_not_share_bytes]()
    suite.test[test_a_moved_map_keeps_its_bytes]()
    suite.test[test_dropping_a_map_unmaps_its_whole_length_once]()
    suite.test[test_a_size_below_one_is_refused]()
    suite.test[test_a_size_no_address_space_holds_is_refused]()
    suite^.run()
