# =============================================================================
# SortedSet: an ordered set of fixed capacity, with ordered range iteration
# =============================================================================
#
# `SortedSet[K]` is the key side of `SortedMap` (what Rust's `BTreeSet` is to
# `BTreeMap`): the keys in ascending order whatever the order they were
# inserted in, a capacity fixed at construction, and the same ranges and the
# same refusal of inserts and removals while a range is open. It is a
# `SortedMap[K, Bool]` whose values are never read, so the two cannot differ
# in order, bounds or refusal.
# =============================================================================

from .sorted_map import SortedMap, SortedRange


struct SortedSet[K: Comparable & Copyable & Movable & Deinitable](
    Movable, Sized
):
    """An ordered set of at most `capacity` keys, iterated in ascending
    order.

    Parameters:
        K: The key type, ordered by its `<`, which must be a strict total
            order.
    """

    var _map: SortedMap[Self.K, Bool]
    """The keys, each with the value True."""

    def __init__(out self, capacity: Int) raises:
        """Make an empty set that holds at most `capacity` keys.

        Raises:
            When `capacity` is negative.
        """
        self._map = SortedMap[Self.K, Bool](capacity)

    def __len__(self) -> Int:
        """The number of keys."""
        return len(self._map)

    def capacity(self) -> Int:
        """The most keys the set holds, as given at construction."""
        return self._map.capacity()

    def is_empty(self) -> Bool:
        """Whether the set has no key."""
        return self._map.is_empty()

    def contains(self, key: Self.K) -> Bool:
        """Whether the set holds `key`."""
        return self._map.contains(key)

    def insert(mut self, var key: Self.K) raises -> Bool:
        """Add `key`; True when it was not in the set.

        Raises:
            When a range is open, or when `key` is new and the set is full.
            The set is unchanged then.
        """
        return not Bool(self._map.insert(key^, True))

    def remove(mut self, key: Self.K) raises -> Bool:
        """Remove `key`; True when it was in the set.

        Raises:
            When a range is open. The set is unchanged then.
        """
        return Bool(self._map.remove(key))

    def open_range(mut self, lo: Self.K, hi: Self.K) -> SortedRange:
        """Open a range over the keys k with lo <= k < hi, in ascending
        order. Empty when hi <= lo. Until it is closed, every insert and
        removal is refused."""
        return self._map.open_range(lo, hi)

    def open_range_from(mut self, lo: Self.K) -> SortedRange:
        """Open a range over the keys k with lo <= k, in ascending order."""
        return self._map.open_range_from(lo)

    def open_range_all(mut self) -> SortedRange:
        """Open a range over every key, in ascending order."""
        return self._map.open_range_all()

    def next(self, mut cursor: SortedRange) -> Bool:
        """Move `cursor` to its next key. False, and no current key, when it
        has none left."""
        return self._map.next(cursor)

    def key(self, cursor: SortedRange) raises -> Self.K:
        """A copy of the current key of `cursor`.

        Raises:
            When `cursor` has no current key.
        """
        return self._map.key(cursor)

    def close_range(mut self, var cursor: SortedRange) raises:
        """Close `cursor`; inserts and removals are accepted again once no
        range is open. A cursor is closed on the set that opened it.

        Raises:
            When no range is open.
        """
        self._map.close_range(cursor^)
