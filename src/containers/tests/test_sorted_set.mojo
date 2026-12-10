# =============================================================================
# Unit tests for SortedSet[K] and its ranges
# =============================================================================
#
# What each test holds:
#   - a range visits keys in ascending order, from every range shape, with
#     half-open bounds and empty ranges
#   - the order keys were inserted in never changes the iteration, and a
#     repeated key is held once
#   - a removal while a range is open is refused, the set is unchanged and
#     the range goes on over every key it had; once closed, removal works
#   - an insert while a range is open is refused; each open range must
#     close, and closing with none open is refused
#   - the capacity bounds new keys, not repeats; a negative capacity is
#     refused
#   - insert, contains and remove report whether the key was there
#   - reading a key with no current entry is refused
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from containers.sorted_map import SortedRange
from containers.sorted_set import SortedSet


def _set_of(order: List[Int]) raises -> SortedSet[Int]:
    """A set of the keys of `order`, inserted in that order."""
    var s = SortedSet[Int](capacity=16)
    for i in range(len(order)):
        _ = s.insert(order[i])
    return s^


def _walk(mut s: SortedSet[Int], var cursor: SortedRange) raises -> String:
    """Every key of `cursor` as "k,k," in the order the range gives them,
    then the range closed."""
    var out = String()
    while s.next(cursor):
        out += String(s.key(cursor)) + ","
    s.close_range(cursor^)
    return out^


def _remove_error(mut s: SortedSet[Int], key: Int) -> String:
    try:
        _ = s.remove(key)
    except e:
        return String(e)
    return "no error"


def _insert_error(mut s: SortedSet[Int], key: Int) -> String:
    try:
        _ = s.insert(key)
    except e:
        return String(e)
    return "no error"


def _close_error(mut s: SortedSet[Int], var cursor: SortedRange) -> String:
    try:
        s.close_range(cursor^)
    except e:
        return String(e)
    return "no error"


def _capacity_error(capacity: Int) -> String:
    try:
        _ = SortedSet[Int](capacity=capacity)
    except e:
        return String(e)
    return "no error"


def _key_error(s: SortedSet[Int], cursor: SortedRange) -> String:
    try:
        _ = s.key(cursor)
    except e:
        return String(e)
    return "no error"


def test_range_visits_keys_in_ascending_order() raises:
    var s = _set_of([50, 10, 40, 20, 30])
    assert_equal(_walk(s, s.open_range(15, 45)), "20,30,40,")
    assert_equal(_walk(s, s.open_range(10, 30)), "10,20,")  # hi is out
    assert_equal(_walk(s, s.open_range_from(30)), "30,40,50,")
    assert_equal(_walk(s, s.open_range_all()), "10,20,30,40,50,")
    assert_equal(_walk(s, s.open_range(30, 30)), "")
    assert_equal(_walk(s, s.open_range(45, 15)), "")
    assert_equal(_walk(s, s.open_range_from(51)), "")
    var empty = SortedSet[Int](capacity=0)
    assert_true(empty.is_empty())
    assert_equal(_walk(empty, empty.open_range_all()), "")


def test_insertion_order_does_not_change_iteration() raises:
    var expected = "10,20,30,40,50,60,70,"
    var ascending = _set_of([10, 20, 30, 40, 50, 60, 70])
    var descending = _set_of([70, 60, 50, 40, 30, 20, 10])
    var interleaved = _set_of([40, 10, 70, 20, 60, 30, 50])
    assert_equal(_walk(ascending, ascending.open_range_all()), expected)
    assert_equal(_walk(descending, descending.open_range_all()), expected)
    assert_equal(_walk(interleaved, interleaved.open_range_all()), expected)
    # A repeated key is held once, wherever it comes in the order.
    var repeats = _set_of([30, 10, 30, 20, 10, 30])
    assert_equal(len(repeats), 3)
    assert_equal(_walk(repeats, repeats.open_range_all()), "10,20,30,")


def test_removal_during_range_is_refused() raises:
    var s = _set_of([10, 20, 30, 40])
    var cursor = s.open_range_from(10)
    assert_true(s.next(cursor))
    assert_equal(s.key(cursor), 10)
    var refused = "a removal is refused while a range is open (1 open)"
    assert_equal(_remove_error(s, 10), refused)
    assert_equal(_remove_error(s, 30), refused)
    assert_equal(_remove_error(s, 99), refused)
    assert_equal(len(s), 4)
    assert_true(s.contains(30))
    var rest = String()
    while s.next(cursor):
        rest += String(s.key(cursor)) + ","
    assert_equal(rest, "20,30,40,")
    s.close_range(cursor^)
    assert_true(s.remove(30))
    assert_equal(_walk(s, s.open_range_all()), "10,20,40,")


def test_insert_during_range_is_refused_and_ranges_must_close() raises:
    var s = _set_of([10, 20])
    var first = s.open_range_all()
    var second = s.open_range(0, 15)
    assert_equal(
        _insert_error(s, 15),
        "an insert is refused while a range is open (2 open)",
    )
    assert_equal(
        _insert_error(s, 10),
        "an insert is refused while a range is open (2 open)",
    )
    s.close_range(first^)
    assert_equal(
        _remove_error(s, 10),
        "a removal is refused while a range is open (1 open)",
    )
    s.close_range(second^)
    assert_true(s.insert(15))
    assert_equal(_walk(s, s.open_range_all()), "10,15,20,")
    var other = _set_of([1])
    var stray = other.open_range_all()
    assert_equal(_close_error(s, stray^), "close_range with no range open")


def test_capacity_bounds_new_keys() raises:
    var s = SortedSet[Int](capacity=2)
    assert_equal(s.capacity(), 2)
    assert_true(s.insert(20))
    assert_true(s.insert(10))
    assert_equal(
        _insert_error(s, 30), "full: the capacity of 2 entries is reached"
    )
    assert_false(s.insert(20))  # a repeat is not a new key: accepted when full
    assert_equal(_walk(s, s.open_range_all()), "10,20,")
    assert_equal(
        _capacity_error(-3), "the capacity must be at least 0, got -3"
    )


def test_insert_contains_remove() raises:
    var s = _set_of([30, 10])
    assert_false(s.is_empty())
    assert_true(s.contains(10))
    assert_false(s.contains(20))
    assert_true(s.insert(20))
    assert_false(s.insert(20))
    assert_equal(len(s), 3)
    assert_false(s.remove(25))
    assert_true(s.remove(10))
    assert_false(s.remove(10))
    assert_false(s.contains(10))
    assert_equal(_walk(s, s.open_range_all()), "20,30,")


def test_reading_without_a_current_entry_is_refused() raises:
    var s = _set_of([10])
    var cursor = s.open_range_all()
    var no_current = (
        "the range has no current entry: call next and read only while it"
        " returns True"
    )
    assert_equal(_key_error(s, cursor), no_current)
    assert_true(s.next(cursor))
    assert_equal(s.key(cursor), 10)
    assert_false(s.next(cursor))
    assert_equal(_key_error(s, cursor), no_current)
    s.close_range(cursor^)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
