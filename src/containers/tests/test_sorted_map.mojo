# =============================================================================
# Unit tests for SortedMap[K, V] and its ranges
# =============================================================================
#
# What each test holds:
#   - a range visits keys in ascending order, from every range shape (an
#     interval, a lower bound, all), each key with its own value
#   - range bounds are half-open: lo is in, hi is out, absent bounds fall
#     between keys
#   - empty ranges: hi below or equal to lo, lo above every key, an empty
#     map; a finished range stays finished
#   - the order keys were inserted in never changes the iteration (Int and
#     String keys), and a replaced value is the last one written
#   - a removal while a range is open is refused, the map is unchanged and
#     the range goes on over every key it had; once closed, removal works
#   - an insert while a range is open is refused, new key or present key
#   - each open range keeps the map refusing until it is closed; closing
#     with none open is refused
#   - the capacity bounds new keys, not replacements; capacity 0 and a
#     negative capacity
#   - get, contains and remove of present and absent keys
#   - reading a key or a value with no current entry is refused
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from containers.sorted_map import SortedMap, SortedRange


def _map_of(order: List[Int]) raises -> SortedMap[Int, String]:
    """A map of the keys of `order`, inserted in that order, each with the
    value "v<key>"."""
    var m = SortedMap[Int, String](capacity=16)
    for i in range(len(order)):
        _ = m.insert(order[i], "v" + String(order[i]))
    return m^


def _walk(mut m: SortedMap[Int, String], var cursor: SortedRange) raises -> String:
    """Every entry of `cursor` as "key=value," in the order the range gives
    them, then the range closed."""
    var out = String()
    while m.next(cursor):
        out += String(m.key(cursor)) + "=" + m.value(cursor) + ","
    m.close_range(cursor^)
    return out^


def _keys(mut m: SortedMap[Int, String]) raises -> String:
    """Every key of `m` in iteration order, as "k,k,"."""
    var cursor = m.open_range_all()
    var out = String()
    while m.next(cursor):
        out += String(m.key(cursor)) + ","
    m.close_range(cursor^)
    return out^


def _remove_error(mut m: SortedMap[Int, String], key: Int) -> String:
    try:
        _ = m.remove(key)
    except e:
        return String(e)
    return "no error"


def _insert_error(
    mut m: SortedMap[Int, String], key: Int, value: String
) -> String:
    try:
        _ = m.insert(key, value.copy())
    except e:
        return String(e)
    return "no error"


def _close_error(mut m: SortedMap[Int, String], var cursor: SortedRange) -> String:
    try:
        m.close_range(cursor^)
    except e:
        return String(e)
    return "no error"


def _capacity_error(capacity: Int) -> String:
    try:
        _ = SortedMap[Int, String](capacity=capacity)
    except e:
        return String(e)
    return "no error"


def _key_error(m: SortedMap[Int, String], cursor: SortedRange) -> String:
    try:
        _ = m.key(cursor)
    except e:
        return String(e)
    return "no error"


def _value_error(m: SortedMap[Int, String], cursor: SortedRange) -> String:
    try:
        _ = m.value(cursor)
    except e:
        return String(e)
    return "no error"


comptime _NO_CURRENT = (
    "the range has no current entry: call next and read only while it"
    " returns True"
)


def test_range_visits_keys_in_ascending_order() raises:
    var m = _map_of([50, 10, 40, 20, 30])
    assert_equal(_walk(m, m.open_range(15, 45)), "20=v20,30=v30,40=v40,")
    assert_equal(_walk(m, m.open_range_from(30)), "30=v30,40=v40,50=v50,")
    assert_equal(
        _walk(m, m.open_range_all()),
        "10=v10,20=v20,30=v30,40=v40,50=v50,",
    )


def test_range_bounds_are_half_open() raises:
    var m = _map_of([30, 10, 20])
    # lo is in, hi is out.
    assert_equal(_walk(m, m.open_range(10, 30)), "10=v10,20=v20,")
    assert_equal(_walk(m, m.open_range(10, 31)), "10=v10,20=v20,30=v30,")
    # Bounds that are not keys fall between keys.
    assert_equal(_walk(m, m.open_range(11, 21)), "20=v20,")
    assert_equal(_walk(m, m.open_range(-5, 11)), "10=v10,")
    assert_equal(_walk(m, m.open_range_from(-5)), "10=v10,20=v20,30=v30,")
    assert_equal(_walk(m, m.open_range_from(30)), "30=v30,")


def test_empty_ranges() raises:
    var m = _map_of([10, 20, 30])
    assert_equal(_walk(m, m.open_range(25, 15)), "")  # hi below lo
    assert_equal(_walk(m, m.open_range(20, 20)), "")  # hi equal to lo
    assert_equal(_walk(m, m.open_range(11, 20)), "")  # no key between
    assert_equal(_walk(m, m.open_range(31, 99)), "")  # lo above every key
    assert_equal(_walk(m, m.open_range_from(31)), "")
    var empty = SortedMap[Int, String](capacity=4)
    assert_true(empty.is_empty())
    assert_equal(_walk(empty, empty.open_range_all()), "")
    assert_equal(_walk(empty, empty.open_range(0, 100)), "")

    # A finished range stays finished.
    var cursor = m.open_range(20, 30)
    assert_true(m.next(cursor))
    assert_equal(m.key(cursor), 20)
    assert_false(m.next(cursor))
    assert_false(m.next(cursor))
    m.close_range(cursor^)


def test_insertion_order_does_not_change_iteration() raises:
    var expected = "10=v10,20=v20,30=v30,40=v40,50=v50,60=v60,70=v70,"
    var ascending = _map_of([10, 20, 30, 40, 50, 60, 70])
    var descending = _map_of([70, 60, 50, 40, 30, 20, 10])
    var interleaved = _map_of([40, 10, 70, 20, 60, 30, 50])
    var middle_out = _map_of([40, 30, 50, 20, 60, 10, 70])
    assert_equal(_walk(ascending, ascending.open_range_all()), expected)
    assert_equal(_walk(descending, descending.open_range_all()), expected)
    assert_equal(_walk(interleaved, interleaved.open_range_all()), expected)
    assert_equal(_walk(middle_out, middle_out.open_range_all()), expected)
    # And the same holds for a range inside the keys.
    assert_equal(
        _walk(interleaved, interleaved.open_range(20, 60)),
        _walk(ascending, ascending.open_range(20, 60)),
    )

    # String keys order by their `<`, not by insertion.
    var names = SortedMap[String, Int](capacity=8)
    _ = names.insert("pear", 3)
    _ = names.insert("apple", 1)
    _ = names.insert("plum", 4)
    _ = names.insert("banana", 2)
    var cursor = names.open_range_all()
    var seen = String()
    while names.next(cursor):
        seen += names.key(cursor) + ":" + String(names.value(cursor)) + ","
    names.close_range(cursor^)
    assert_equal(seen, "apple:1,banana:2,pear:3,plum:4,")

    # A key written twice keeps one entry, with the last value.
    var m = _map_of([20, 10])
    var old = m.insert(10, "second")
    assert_equal(old.value(), "v10")
    assert_equal(len(m), 2)
    assert_equal(_walk(m, m.open_range_all()), "10=second,20=v20,")


def test_removal_during_range_is_refused() raises:
    var m = _map_of([10, 20, 30, 40])
    var cursor = m.open_range(10, 50)
    assert_true(m.next(cursor))
    assert_equal(m.key(cursor), 10)
    var refused = "a removal is refused while a range is open (1 open)"
    # The current key, a key the range has yet to visit, an absent key.
    assert_equal(_remove_error(m, 10), refused)
    assert_equal(_remove_error(m, 30), refused)
    assert_equal(_remove_error(m, 99), refused)
    # Nothing was removed, and the range goes on over every key it had.
    assert_equal(len(m), 4)
    assert_true(m.contains(10))
    assert_true(m.contains(30))
    var rest = String()
    while m.next(cursor):
        rest += String(m.key(cursor)) + ","
    assert_equal(rest, "20,30,40,")
    m.close_range(cursor^)
    # Closed: removal works again.
    assert_equal(m.remove(30).value(), "v30")
    assert_equal(_keys(m), "10,20,40,")


def test_insert_during_range_is_refused() raises:
    var m = _map_of([10, 20])
    var cursor = m.open_range_from(0)
    var refused = "an insert is refused while a range is open (1 open)"
    assert_equal(_insert_error(m, 15, "new"), refused)  # a new key
    assert_equal(_insert_error(m, 20, "replaced"), refused)  # a present key
    assert_equal(len(m), 2)
    assert_false(m.contains(15))
    assert_equal(m.get(20).value(), "v20")
    m.close_range(cursor^)
    assert_true(not m.insert(15, "new"))
    assert_equal(_keys(m), "10,15,20,")


def test_each_open_range_must_close() raises:
    var m = _map_of([10, 20])
    var first = m.open_range_all()
    var second = m.open_range_from(20)
    assert_equal(
        _remove_error(m, 10),
        "a removal is refused while a range is open (2 open)",
    )
    m.close_range(first^)
    assert_equal(
        _remove_error(m, 10),
        "a removal is refused while a range is open (1 open)",
    )
    m.close_range(second^)
    assert_equal(m.remove(10).value(), "v10")
    # A range closed on a map with none open is refused.
    var other = _map_of([1])
    var stray = other.open_range_all()
    assert_equal(_close_error(m, stray^), "close_range with no range open")


def test_capacity_bounds_new_keys() raises:
    var m = SortedMap[Int, String](capacity=2)
    assert_equal(m.capacity(), 2)
    assert_true(not m.insert(20, "a"))
    assert_true(not m.insert(10, "b"))
    var full = "full: the capacity of 2 entries is reached"
    assert_equal(_insert_error(m, 30, "c"), full)
    assert_equal(_insert_error(m, 5, "d"), full)
    assert_equal(_keys(m), "10,20,")
    # A replacement is not a new key: accepted when full.
    assert_equal(m.insert(20, "e").value(), "a")
    assert_equal(m.get(20).value(), "e")
    # A removal makes room.
    _ = m.remove(10)
    assert_true(not m.insert(30, "c"))
    assert_equal(_keys(m), "20,30,")

    var none = SortedMap[Int, String](capacity=0)
    assert_equal(
        _insert_error(none, 1, "x"), "full: the capacity of 0 entries is reached"
    )
    assert_equal(
        _capacity_error(-1), "the capacity must be at least 0, got -1"
    )


def test_get_contains_remove() raises:
    var m = _map_of([30, 10, 20])
    assert_equal(len(m), 3)
    assert_false(m.is_empty())
    assert_equal(m.get(20).value(), "v20")
    assert_false(Bool(m.get(25)))
    assert_false(Bool(m.get(5)))
    assert_false(Bool(m.get(35)))
    assert_true(m.contains(10))
    assert_false(m.contains(15))
    assert_false(Bool(m.remove(25)))  # absent: nothing changes
    assert_equal(len(m), 3)
    assert_equal(m.remove(20).value(), "v20")
    assert_false(m.contains(20))
    assert_equal(_walk(m, m.open_range_all()), "10=v10,30=v30,")
    assert_equal(m.remove(10).value(), "v10")
    assert_equal(m.remove(30).value(), "v30")
    assert_true(m.is_empty())


def test_reading_without_a_current_entry_is_refused() raises:
    var m = _map_of([10, 20, 30])
    var cursor = m.open_range_all()
    # Before the first next.
    assert_equal(_key_error(m, cursor), _NO_CURRENT)
    assert_equal(_value_error(m, cursor), _NO_CURRENT)
    while m.next(cursor):
        pass
    # After the next that returned False.
    assert_equal(_key_error(m, cursor), _NO_CURRENT)
    assert_equal(_value_error(m, cursor), _NO_CURRENT)
    m.close_range(cursor^)

    # A cursor at the third entry of a map read against a map of one entry
    # is refused, not read out of bounds.
    var wide = m.open_range_all()
    _ = m.next(wide)
    _ = m.next(wide)
    _ = m.next(wide)
    assert_equal(m.key(wide), 30)
    var small = _map_of([1])
    assert_equal(_key_error(small, wide), _NO_CURRENT)
    m.close_range(wide^)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
