# =============================================================================
# Unit tests for LruIndex[K]: the recency order, the byte budget and the count
# budget.
#
# `_drain` pops every key oldest first, so it reads the whole recency order
# and empties the index; a test that needs the index afterwards drains last.
#
# Tests:
#   1. a new index is empty and reports the budgets it was built with
#   2. the constructor refuses a count or byte budget below one, by its text
#   3. keys come out least recently inserted first
#   4. touch moves a key to newest; touch of a missing key changes nothing
#   5. contains, oldest and the size lookups do not reorder
#   6. inserting a present key replaces its size and moves it to newest
#   7. the count budget holds after every insert, evicting oldest first
#   8. the byte budget holds after every insert, evicting oldest first, and
#      one insert can evict several keys
#   9. an exact fit evicts nothing; one byte more evicts the oldest
#  10. an entry of exactly the byte budget evicts every other key
#  11. each budget evicts on its own when the other has room
#  12. an entry larger than the byte budget is refused and changes nothing,
#      also when its key is present
#  13. a negative size is refused, by its text, and changes nothing
#  14. remove of the oldest, the newest, a middle key, the only key, and a
#      missing key
#  15. pop_oldest and oldest on an empty index answer none
#  16. insert appends the evicted keys to the caller's list
#  17. zero-byte entries count against the count budget
#  18. a full index reuses the slots of evicted and removed keys
#  19. String keys
#  20. a long fixed sequence of operations matches a list model step by step
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from containers.lru_index import LruIndex


def _drain(mut index: LruIndex[Int]) -> List[Int]:
    """Every key, oldest first; the index is empty afterwards."""
    var keys = List[Int]()
    while True:
        var key = index.pop_oldest()
        if not key:
            break
        keys.append(key.value())
    return keys^


def _assert_keys(got: List[Int], want: List[Int], what: String) raises:
    assert_equal(len(got), len(want), what + ": count")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": key " + String(i))


def _refusal(max_count: Int, max_bytes: Int) -> String:
    """The text the constructor raises, or "" when it builds."""
    try:
        _ = LruIndex[Int](max_count, max_bytes)
    except e:
        return String(e)
    return String("")


def test_new_index_is_empty_and_reports_its_budgets() raises:
    var index = LruIndex[Int](3, 100)
    assert_equal(len(index), 0)
    assert_equal(index.used_bytes(), 0)
    assert_equal(index.max_count(), 3)
    assert_equal(index.max_bytes(), 100)
    assert_false(index.oldest())
    assert_false(7 in index)


def test_constructor_refuses_a_budget_below_one() raises:
    assert_equal(
        _refusal(0, 100),
        "LruIndex: the count budget must be at least 1, got 0",
    )
    assert_equal(
        _refusal(-4, 100),
        "LruIndex: the count budget must be at least 1, got -4",
    )
    assert_equal(
        _refusal(3, 0),
        "LruIndex: the byte budget must be at least 1, got 0",
    )
    assert_equal(
        _refusal(3, -1),
        "LruIndex: the byte budget must be at least 1, got -1",
    )
    assert_equal(_refusal(1, 1), "")


def test_keys_come_out_least_recently_inserted_first() raises:
    var index = LruIndex[Int](8, 1000)
    var evicted = List[Int]()
    for key in [5, 3, 9, 1]:
        assert_true(index.insert(key, 10, evicted))
    assert_equal(len(evicted), 0)
    assert_equal(index.oldest().value(), 5)
    _assert_keys(_drain(index), [5, 3, 9, 1], "insertion order")
    assert_equal(len(index), 0)
    assert_equal(index.used_bytes(), 0)


def test_touch_moves_a_key_to_newest() raises:
    var index = LruIndex[Int](8, 1000)
    var evicted = List[Int]()
    for key in [1, 2, 3]:
        _ = index.insert(key, 10, evicted)
    assert_true(index.touch(1))  # the oldest becomes the newest
    assert_true(index.touch(3))  # the newest stays the newest
    assert_false(index.touch(4))  # missing: nothing changes
    assert_equal(len(index), 3)
    assert_equal(index.used_bytes(), 30)
    _assert_keys(_drain(index), [2, 1, 3], "after touches")


def test_lookups_do_not_reorder() raises:
    var index = LruIndex[Int](8, 1000)
    var evicted = List[Int]()
    _ = index.insert(1, 11, evicted)
    _ = index.insert(2, 22, evicted)
    assert_true(1 in index)
    assert_false(3 in index)
    assert_equal(index.size_of(1).value(), 11)
    assert_equal(index.size_of(2).value(), 22)
    assert_false(index.size_of(3))
    assert_equal(index.oldest().value(), 1)
    assert_equal(index.oldest().value(), 1)  # a peek removes nothing
    assert_equal(len(index), 2)
    _assert_keys(_drain(index), [1, 2], "after lookups")


def test_insert_of_a_present_key_replaces_its_size_and_moves_it_to_newest() raises:
    var index = LruIndex[Int](8, 100)
    var evicted = List[Int]()
    _ = index.insert(1, 10, evicted)
    _ = index.insert(2, 10, evicted)
    _ = index.insert(3, 10, evicted)
    assert_true(index.insert(1, 30, evicted))
    assert_equal(len(evicted), 0)
    assert_equal(len(index), 3)
    assert_equal(index.used_bytes(), 50)
    assert_equal(index.size_of(1).value(), 30)
    # A smaller size gives the bytes back.
    assert_true(index.insert(2, 4, evicted))
    assert_equal(index.used_bytes(), 44)
    # Growing a present key evicts others, never the key itself.
    assert_true(index.insert(3, 90, evicted))
    _assert_keys(evicted, [1, 2], "evicted by the grown key")
    assert_equal(index.used_bytes(), 90)
    _assert_keys(_drain(index), [3], "after replacing")


def test_count_budget_holds_after_every_insert() raises:
    var index = LruIndex[Int](3, 1_000_000)
    for key in range(1, 11):
        var evicted = List[Int]()
        assert_true(index.insert(key, 1, evicted))
        assert_true(len(index) <= 3, "count after inserting " + String(key))
        if key <= 3:
            assert_equal(len(evicted), 0, "room for key " + String(key))
        else:
            _assert_keys(evicted, [key - 3], "evicted by key " + String(key))
    assert_equal(len(index), 3)
    assert_equal(index.used_bytes(), 3)
    _assert_keys(_drain(index), [8, 9, 10], "the newest three")


def test_byte_budget_holds_after_every_insert() raises:
    var index = LruIndex[Int](100, 100)
    var evicted = List[Int]()
    assert_true(index.insert(1, 40, evicted))
    assert_true(index.insert(2, 40, evicted))
    assert_equal(len(evicted), 0)
    assert_true(index.insert(3, 40, evicted))
    _assert_keys(evicted, [1], "120 bytes asked of 100")
    assert_equal(index.used_bytes(), 80)
    evicted.clear()
    assert_true(index.insert(4, 90, evicted))
    _assert_keys(evicted, [2, 3], "one insert evicts two, oldest first")
    assert_equal(index.used_bytes(), 90)
    assert_equal(len(index), 1)
    _assert_keys(_drain(index), [4], "after the large insert")


def test_an_exact_fit_evicts_nothing() raises:
    var index = LruIndex[Int](100, 100)
    var evicted = List[Int]()
    _ = index.insert(1, 60, evicted)
    assert_true(index.insert(2, 40, evicted))
    assert_equal(len(evicted), 0)
    assert_equal(index.used_bytes(), 100)
    assert_true(index.insert(3, 1, evicted))
    _assert_keys(evicted, [1], "one byte past the budget")
    assert_equal(index.used_bytes(), 41)


def test_an_entry_of_exactly_the_byte_budget_evicts_every_other_key() raises:
    var index = LruIndex[Int](100, 100)
    var evicted = List[Int]()
    for key in range(1, 6):
        _ = index.insert(key, 10, evicted)
    assert_true(index.insert(9, 100, evicted))
    _assert_keys(evicted, [1, 2, 3, 4, 5], "evicted by a whole-budget entry")
    assert_equal(index.used_bytes(), 100)
    _assert_keys(_drain(index), [9], "the whole-budget entry stays")


def test_each_budget_evicts_on_its_own() raises:
    var index = LruIndex[Int](2, 100)
    var evicted = List[Int]()
    _ = index.insert(1, 1, evicted)
    _ = index.insert(2, 1, evicted)
    # 4 bytes of 100: only the count budget is short.
    assert_true(index.insert(3, 2, evicted))
    _assert_keys(evicted, [1], "count budget")
    evicted.clear()
    # Replacing key 2 leaves one key of two: only the byte budget is short
    # (2 + 99 bytes of 100).
    _ = index.touch(2)
    assert_true(index.insert(2, 99, evicted))
    _assert_keys(evicted, [3], "byte budget")
    assert_equal(len(index), 1)
    assert_equal(index.used_bytes(), 99)


def test_an_entry_larger_than_the_byte_budget_is_refused() raises:
    var index = LruIndex[Int](8, 100)
    var evicted = List[Int]()
    _ = index.insert(1, 50, evicted)
    _ = index.insert(2, 50, evicted)
    assert_false(index.insert(3, 101, evicted))
    assert_equal(len(evicted), 0)
    assert_false(3 in index)
    # A present key asked to grow past the budget keeps its size and place.
    assert_false(index.insert(1, 101, evicted))
    assert_equal(len(evicted), 0)
    assert_equal(index.size_of(1).value(), 50)
    assert_equal(index.used_bytes(), 100)
    _assert_keys(_drain(index), [1, 2], "unchanged by the refusals")


def test_a_negative_size_is_refused() raises:
    var index = LruIndex[Int](8, 100)
    var evicted = List[Int]()
    _ = index.insert(1, 50, evicted)
    var text = String("")
    try:
        _ = index.insert(2, -1, evicted)
    except e:
        text = String(e)
    assert_equal(text, "LruIndex.insert: the size must be at least 0, got -1")
    assert_false(2 in index)
    assert_equal(len(index), 1)
    assert_equal(index.used_bytes(), 50)


def test_remove() raises:
    var index = LruIndex[Int](8, 1000)
    var evicted = List[Int]()
    for key in range(1, 6):
        _ = index.insert(key, key, evicted)
    assert_true(index.remove(1))  # the oldest
    assert_true(index.remove(5))  # the newest
    assert_true(index.remove(3))  # a middle key
    assert_false(index.remove(3))  # gone already
    assert_false(index.remove(42))  # never there
    assert_equal(len(index), 2)
    assert_equal(index.used_bytes(), 2 + 4)
    assert_equal(index.oldest().value(), 2)
    assert_true(index.remove(2))
    assert_true(index.remove(4))  # the only key
    assert_equal(len(index), 0)
    assert_equal(index.used_bytes(), 0)
    assert_false(index.oldest())
    # The emptied index takes keys again, in order.
    _ = index.insert(7, 1, evicted)
    _ = index.insert(6, 1, evicted)
    _assert_keys(_drain(index), [7, 6], "after emptying by remove")


def test_an_empty_index_has_no_oldest() raises:
    var index = LruIndex[Int](1, 1)
    assert_false(index.pop_oldest())
    assert_false(index.oldest())
    var evicted = List[Int]()
    _ = index.insert(1, 1, evicted)
    assert_equal(index.pop_oldest().value(), 1)
    assert_false(index.pop_oldest())
    assert_equal(index.used_bytes(), 0)


def test_insert_appends_to_the_callers_list() raises:
    var index = LruIndex[Int](1, 100)
    var evicted: List[Int] = [-1]
    _ = index.insert(1, 1, evicted)
    _ = index.insert(2, 1, evicted)
    _assert_keys(evicted, [-1, 1], "kept what the caller had")


def test_zero_byte_entries_count_against_the_count_budget() raises:
    var index = LruIndex[Int](2, 1)
    var evicted = List[Int]()
    for key in range(1, 5):
        assert_true(index.insert(key, 0, evicted))
    _assert_keys(evicted, [1, 2], "zero-byte keys past the count")
    assert_equal(index.used_bytes(), 0)
    _assert_keys(_drain(index), [3, 4], "the newest two")


def test_a_full_index_reuses_its_slots() raises:
    var index = LruIndex[Int](2, 1000)
    var evicted = List[Int]()
    for key in range(1000):
        assert_true(index.insert(key, 3, evicted))
        if key % 7 == 0:
            assert_true(index.remove(key))
        assert_true(len(index) <= 2)
        assert_true(index.used_bytes() <= 6)
    _assert_keys(_drain(index), [998, 999], "after a thousand inserts")


def test_string_keys() raises:
    var index = LruIndex[String](2, 100)
    var evicted = List[String]()
    _ = index.insert("a", 10, evicted)
    _ = index.insert("b", 10, evicted)
    assert_true(index.touch("a"))
    _ = index.insert("c", 10, evicted)
    assert_equal(len(evicted), 1)
    assert_equal(evicted[0], "b")
    assert_true("a" in index)
    assert_equal(index.oldest().value(), "a")
    assert_true(index.remove("a"))
    assert_equal(index.pop_oldest().value(), "c")
    assert_false(index.pop_oldest())


# --- A list model --------------------------------------------------------------
#
# The model keeps keys and sizes in two lists, oldest first, and does every
# step by a linear scan: slow and plainly right.


struct _Model(Movable):
    var keys: List[Int]
    var sizes: List[Int]
    var max_count: Int
    var max_bytes: Int

    def __init__(out self, max_count: Int, max_bytes: Int):
        self.keys = List[Int]()
        self.sizes = List[Int]()
        self.max_count = max_count
        self.max_bytes = max_bytes

    def find(self, key: Int) -> Int:
        for i in range(len(self.keys)):
            if self.keys[i] == key:
                return i
        return -1

    def used(self) -> Int:
        var total = 0
        for size in self.sizes:
            total += size
        return total

    def take(mut self, i: Int):
        _ = self.keys.pop(i)
        _ = self.sizes.pop(i)

    def touch(mut self, key: Int) -> Bool:
        var i = self.find(key)
        if i < 0:
            return False
        var size = self.sizes[i]
        self.take(i)
        self.keys.append(key)
        self.sizes.append(size)
        return True

    def insert(mut self, key: Int, size: Int, mut evicted: List[Int]) -> Bool:
        if size > self.max_bytes:
            return False
        var i = self.find(key)
        if i >= 0:
            self.take(i)
        while len(self.keys) >= self.max_count or self.used() + size > self.max_bytes:
            evicted.append(self.keys[0])
            self.take(0)
        self.keys.append(key)
        self.sizes.append(size)
        return True

    def remove(mut self, key: Int) -> Bool:
        var i = self.find(key)
        if i < 0:
            return False
        self.take(i)
        return True


def test_a_long_sequence_matches_the_list_model() raises:
    """Pseudo-random operations from a fixed seed, checked after each step."""
    var index = LruIndex[Int](5, 64)
    var model = _Model(5, 64)
    var state: UInt64 = 0x9E3779B97F4A7C15
    for step in range(5000):
        state = state * 6364136223846793005 + 1442695040888963407
        var draw = Int(state >> 33)
        var op = draw % 10
        var key = (draw // 10) % 9
        var size = (draw // 90) % 70  # sometimes past the 64-byte budget
        var what = "step " + String(step)
        if op < 5:
            var got_evicted = List[Int]()
            var want_evicted = List[Int]()
            assert_equal(
                index.insert(key, size, got_evicted),
                model.insert(key, size, want_evicted),
                what + ": insert",
            )
            _assert_keys(got_evicted, want_evicted, what + ": evicted")
        elif op < 7:
            assert_equal(index.touch(key), model.touch(key), what + ": touch")
        elif op < 9:
            assert_equal(index.remove(key), model.remove(key), what + ": remove")
        else:
            var got = index.pop_oldest()
            if len(model.keys) == 0:
                assert_false(got, what + ": pop of empty")
            else:
                assert_equal(got.value(), model.keys[0], what + ": pop")
                model.take(0)
        assert_equal(len(index), len(model.keys), what + ": count")
        assert_equal(index.used_bytes(), model.used(), what + ": bytes")
        assert_true(len(index) <= 5, what + ": count budget")
        assert_true(index.used_bytes() <= 64, what + ": byte budget")
        if len(model.keys) > 0:
            assert_equal(index.oldest().value(), model.keys[0], what + ": oldest")
    var want = model.keys.copy()
    _assert_keys(_drain(index), want, "final order")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
