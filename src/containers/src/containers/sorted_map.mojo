# =============================================================================
# SortedMap: an ordered map of fixed capacity, with ordered range iteration
# =============================================================================
#
# `SortedMap[K, V]` keeps its entries in ascending key order, whatever the
# order they were inserted in, and visits them in that order: all of them, the
# keys from a lower bound up, or the keys in a half-open interval [lo, hi).
# It is what Rust's `BTreeMap` is to code that needs a stable iteration
# order.
#
# Bounded by construction: the capacity is fixed when the map is made and
# both backing lists are reserved to it then. Inserting a new key into a full
# map is refused (raises); replacing the value of a key that is present is not
# an insert of a new key and is accepted at any fill.
#
# Storage: two parallel lists, the keys sorted ascending and the value of
# key i at index i. A lookup is a binary search on `<` alone (two keys are
# equal when neither is less than the other). An insert or a removal shifts
# the entries after it, O(n) moves; a lookup is O(log n).
#
# Ranges: a range is a cursor (`SortedRange`) over positions of the key list,
# opened and closed on the map. While any range is open, every insert and
# every removal is refused (raises) and the map is unchanged: a shift would
# move entries under the cursor, so that a range skipped or repeated an entry.
# This is the run-time form of what the borrow checker refuses in Rust (a
# `BTreeMap` cannot change while a `range` over it is alive). A range that is
# never closed keeps the map refusing changes, a loud failure, never a silent
# skip.
#
# No pointer appears anywhere in this module: the cursor holds positions, and
# the map is passed to each step.
# =============================================================================


struct SortedRange(Movable):
    """A cursor over the entries of a `SortedMap` or a `SortedSet` in key
    order.

    Made by the `open_range*` methods of the map or set and given back to its
    `close_range`. It holds positions only: each step reads the map or set it
    is passed (`next`, `key`, `value`). It cannot be copied, so one open
    range is closed once.
    """

    var _next: Int
    """The position `next` moves to."""
    var _end: Int
    """One past the last position of the range."""
    var _cur: Int
    """The current position; -1 before the first `next`, and after a `next`
    that found no further entry."""

    def __init__(out self, start: Int, end: Int):
        self._next = start
        self._end = end
        self._cur = -1


struct SortedMap[
    K: Comparable & Copyable & Movable & Deinitable,
    V: Copyable & Movable & Deinitable,
](Movable, Sized):
    """An ordered map of at most `capacity` entries, iterated in ascending key
    order.

    Parameters:
        K: The key type, ordered by its `<`, which must be a strict total
            order (no two keys unordered, as a NaN is with every Float64).
        V: The value type.
    """

    var _keys: List[Self.K]
    """The keys, strictly ascending."""
    var _values: List[Self.V]
    """The value of `_keys[i]` at index i."""
    var _capacity: Int
    """The most entries the map holds; fixed at construction."""
    var _open_ranges: Int
    """How many ranges are open; inserts and removals are refused while it
    is above 0."""

    def __init__(out self, capacity: Int) raises:
        """Make an empty map that holds at most `capacity` entries.

        Args:
            capacity: The most entries the map will hold, at least 0.

        Raises:
            When `capacity` is negative.
        """
        if capacity < 0:
            raise Error(
                "the capacity must be at least 0, got "
                + String(capacity)
            )
        self._keys = List[Self.K](capacity=capacity)
        self._values = List[Self.V](capacity=capacity)
        self._capacity = capacity
        self._open_ranges = 0

    def __len__(self) -> Int:
        """The number of entries."""
        return len(self._keys)

    def capacity(self) -> Int:
        """The most entries the map holds, as given at construction."""
        return self._capacity

    def is_empty(self) -> Bool:
        """Whether the map has no entry."""
        return len(self._keys) == 0

    def _lower_bound(self, key: Self.K) -> Int:
        """The first position whose key is not less than `key`; the length
        when every key is less."""
        var lo = 0
        var hi = len(self._keys)
        while lo < hi:
            var mid = (lo + hi) // 2
            if self._keys[mid] < key:
                lo = mid + 1
            else:
                hi = mid
        return lo

    def _find(self, key: Self.K) -> Int:
        """The position of `key`, or -1 when the map does not hold it."""
        var at = self._lower_bound(key)
        if at < len(self._keys) and not (key < self._keys[at]):
            return at
        return -1

    def contains(self, key: Self.K) -> Bool:
        """Whether the map holds `key`."""
        return self._find(key) >= 0

    def get(self, key: Self.K) -> Optional[Self.V]:
        """A copy of the value of `key`, or None when the map does not hold
        it."""
        var at = self._find(key)
        if at < 0:
            return None
        return self._values[at].copy()

    def _refuse_while_open(self, what: String) raises:
        if self._open_ranges > 0:
            raise Error(
                what
                + " is refused while a range is open ("
                + String(self._open_ranges)
                + " open)"
            )

    def insert(
        mut self, var key: Self.K, var value: Self.V
    ) raises -> Optional[Self.V]:
        """Set the value of `key`, and return the value it replaced, or None
        when `key` is new.

        Raises:
            When a range is open, or when `key` is new and the map is full.
            The map is unchanged then.
        """
        self._refuse_while_open("an insert")
        var at = self._lower_bound(key)
        if at < len(self._keys) and not (key < self._keys[at]):
            var old = self._values[at].copy()
            self._values[at] = value^
            return old^
        if len(self._keys) >= self._capacity:
            raise Error(
                "full: the capacity of "
                + String(self._capacity)
                + " entries is reached"
            )
        self._keys.insert(at, key^)
        self._values.insert(at, value^)
        return None

    def remove(mut self, key: Self.K) raises -> Optional[Self.V]:
        """Remove `key`, and return its value, or None when the map does not
        hold it.

        Raises:
            When a range is open. The map is unchanged then.
        """
        self._refuse_while_open("a removal")
        var at = self._find(key)
        if at < 0:
            return None
        _ = self._keys.pop(at)
        return self._values.pop(at)

    def _open(mut self, start: Int, end: Int) -> SortedRange:
        self._open_ranges += 1
        return SortedRange(start, end)

    def open_range(mut self, lo: Self.K, hi: Self.K) -> SortedRange:
        """Open a range over the keys k with lo <= k < hi, in ascending
        order (Rust's `range(lo..hi)`). Empty when hi <= lo.

        Until it is given back to `close_range`, every insert and removal is
        refused.
        """
        var start = self._lower_bound(lo)
        var end = self._lower_bound(hi)
        if end < start:
            end = start
        return self._open(start, end)

    def open_range_from(mut self, lo: Self.K) -> SortedRange:
        """Open a range over the keys k with lo <= k, in ascending order
        (Rust's `range(lo..)`)."""
        return self._open(self._lower_bound(lo), len(self._keys))

    def open_range_all(mut self) -> SortedRange:
        """Open a range over every key, in ascending order (Rust's
        `iter()`)."""
        return self._open(0, len(self._keys))

    def next(self, mut cursor: SortedRange) -> Bool:
        """Move `cursor` to its next entry. False, and no current entry, when
        it has none left."""
        if cursor._next < cursor._end:
            cursor._cur = cursor._next
            cursor._next += 1
            return True
        cursor._cur = -1
        return False

    def _current(self, cursor: SortedRange) raises -> Int:
        if cursor._cur < 0 or cursor._cur >= len(self._keys):
            raise Error(
                "the range has no current entry: call next and"
                " read only while it returns True"
            )
        return cursor._cur

    def key(self, cursor: SortedRange) raises -> Self.K:
        """A copy of the key of the current entry of `cursor`.

        Raises:
            When `cursor` has no current entry (before the first `next`, or
            after a `next` that returned False).
        """
        return self._keys[self._current(cursor)].copy()

    def value(self, cursor: SortedRange) raises -> Self.V:
        """A copy of the value of the current entry of `cursor`.

        Raises:
            When `cursor` has no current entry (before the first `next`, or
            after a `next` that returned False).
        """
        return self._values[self._current(cursor)].copy()

    def close_range(mut self, var cursor: SortedRange) raises:
        """Close `cursor`; inserts and removals are accepted again once no
        range is open. A cursor is closed on the map that opened it: the map
        counts its open ranges and does not tell one cursor from another.

        Raises:
            When no range is open.
        """
        _ = cursor^
        if self._open_ranges == 0:
            raise Error("close_range with no range open")
        self._open_ranges -= 1
