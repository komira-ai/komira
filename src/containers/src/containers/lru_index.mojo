# =============================================================================
# LruIndex[K]: a recency order of keys with a count budget and a byte budget
# =============================================================================
#
# The index holds keys and a size in bytes for each, never the values: a
# cache keeps its values in its own store and asks the index which keys to
# drop. `insert` hands the keys it evicts to the caller, oldest first, so the
# caller frees their values.
#
# Both budgets are fixed when the index is made and hold after every call:
#
#   len(index) <= max_count          used_bytes() <= max_bytes
#
# An insert that would break either evicts the least recently used keys until
# the new key fits. A key is used when it is inserted or touched. An entry
# larger than the whole byte budget is refused and the index is left as it
# was, so the key just inserted is never its own victim.
#
# Layout. Each key lives in a slot; the slot arrays (`_keys`, `_sizes`,
# `_older`, `_newer`, `_free`) are reserved at `max_count` when the index is
# made and never grow past it. `_older` and `_newer` link the slots into one list from
# `_oldest` to `_newest` by slot number (`_NIL` ends it). A slot freed by an
# eviction or a removal goes on `_free` and is the next one used. `_slot_of`
# maps each key to its slot; it is not reserved up front, and grows as a
# `Dict` does to hold at most `max_count` keys. Every call is O(1) amortized
# apart from the hashing of the key, and an insert is O(1) more per key it
# evicts.
#
# Invariants, after every public call:
#   I1. `_slot_of` holds exactly the keys on the list from `_oldest` to
#       `_newest`, each in the slot it maps to.
#   I2. A slot is either on that list or on `_free`, never both.
#   I3. `_used_bytes` is the sum of `_sizes` over the slots on the list.
#   I4. len(_slot_of) <= _max_count and _used_bytes <= _max_bytes.
# =============================================================================

from std.collections.dict import KeyElement

comptime _NIL: Int = -1
"""The slot number that ends the recency list."""


struct LruIndex[K: KeyElement & Copyable & Deinitable](Movable, Sized):
    """A recency order of keys, each with a size in bytes, held within a count
    budget and a byte budget.

    `insert` adds a key as the most recently used and evicts the least
    recently used keys until both budgets hold; `touch` makes a key the most
    recently used. The caller keeps the values.

    Parameters:
        K: The key type: copyable, hashable and comparable for equality.
    """

    var _slot_of: Dict[Self.K, Int]
    var _keys: List[Self.K]
    var _sizes: List[Int]
    var _older: List[Int]
    var _newer: List[Int]
    var _free: List[Int]
    var _oldest: Int
    var _newest: Int
    var _used_bytes: Int
    var _max_count: Int
    var _max_bytes: Int

    def __init__(out self, max_count: Int, max_bytes: Int) raises:
        """Make an empty index.

        Args:
            max_count: The most keys the index holds, at least 1.
            max_bytes: The most bytes the sizes of its keys add up to, at
                least 1.

        Raises:
            "LruIndex: the count budget must be at least 1, got <n>" or
            "LruIndex: the byte budget must be at least 1, got <n>".
        """
        if max_count < 1:
            raise Error(
                "LruIndex: the count budget must be at least 1, got "
                + String(max_count)
            )
        if max_bytes < 1:
            raise Error(
                "LruIndex: the byte budget must be at least 1, got "
                + String(max_bytes)
            )
        self._slot_of = Dict[Self.K, Int]()
        self._keys = List[Self.K](capacity=max_count)
        self._sizes = List[Int](capacity=max_count)
        self._older = List[Int](capacity=max_count)
        self._newer = List[Int](capacity=max_count)
        self._free = List[Int](capacity=max_count)
        self._oldest = _NIL
        self._newest = _NIL
        self._used_bytes = 0
        self._max_count = max_count
        self._max_bytes = max_bytes

    def __len__(self) -> Int:
        """The number of keys held."""
        return len(self._slot_of)

    def __contains__(self, key: Self.K) -> Bool:
        """Whether the index holds `key`. The order does not change."""
        return key in self._slot_of

    def used_bytes(self) -> Int:
        """The sum of the sizes of the keys held."""
        return self._used_bytes

    def max_count(self) -> Int:
        """The count budget the index was made with."""
        return self._max_count

    def max_bytes(self) -> Int:
        """The byte budget the index was made with."""
        return self._max_bytes

    def insert(
        mut self, key: Self.K, size: Int, mut evicted: List[Self.K]
    ) raises -> Bool:
        """Hold `key` with `size` bytes as the most recently used key.

        A key already held takes the new size and moves to most recently
        used. Before the key is placed, the least recently used other keys
        are evicted until it fits both budgets; each is appended to
        `evicted`, oldest first. `evicted` is not cleared first.

        Args:
            key: The key.
            size: Its size in bytes, at least 0.
            evicted: The list the evicted keys are appended to.

        Returns:
            True when the key is held. False when `size` is larger than the
            byte budget: nothing is evicted, and a key already held keeps
            its old size and place.

        Raises:
            "LruIndex.insert: the size must be at least 0, got <n>"; the
            index is unchanged.
        """
        if size < 0:
            raise Error(
                "LruIndex.insert: the size must be at least 0, got "
                + String(size)
            )
        if size > self._max_bytes:
            return False
        var present = self._slot_of.get(key)
        if present:
            _ = self._take(present.value())
        # The loop ends: while either budget is short the list is not empty
        # (len >= max_count >= 1, or used_bytes > max_bytes - size >= 0).
        while (
            len(self._slot_of) >= self._max_count
            or size > self._max_bytes - self._used_bytes
        ):
            evicted.append(self._take(self._oldest))
        var slot: Int
        if len(self._free) > 0:
            slot = self._free.pop()
            self._keys[slot] = key.copy()
            self._sizes[slot] = size
        else:
            # Fewer than max_count slots were ever used: the reserved
            # capacity takes one more without growing.
            slot = len(self._keys)
            self._keys.append(key.copy())
            self._sizes.append(size)
            self._older.append(_NIL)
            self._newer.append(_NIL)
        self._slot_of[key.copy()] = slot
        self._used_bytes += size
        self._link_newest(slot)
        return True

    def touch(mut self, key: Self.K) -> Bool:
        """Make `key` the most recently used key.

        Returns:
            True when the index holds `key`; False, and nothing changes,
            when it does not.
        """
        var present = self._slot_of.get(key)
        if not present:
            return False
        var slot = present.value()
        self._unlink(slot)
        self._link_newest(slot)
        return True

    def remove(mut self, key: Self.K) -> Bool:
        """Drop `key` and give back its bytes.

        Returns:
            True when the index held `key`; False, and nothing changes,
            when it did not.
        """
        var present = self._slot_of.get(key)
        if not present:
            return False
        _ = self._take(present.value())
        return True

    def pop_oldest(mut self) -> Optional[Self.K]:
        """Drop the least recently used key and return it, or return none
        when the index is empty."""
        if self._oldest == _NIL:
            return None
        return self._take(self._oldest)

    # --- slots ----------------------------------------------------------------

    def _unlink(mut self, slot: Int):
        """Take `slot` off the recency list."""
        var older = self._older[slot]
        var newer = self._newer[slot]
        if older == _NIL:
            self._oldest = newer
        else:
            self._newer[older] = newer
        if newer == _NIL:
            self._newest = older
        else:
            self._older[newer] = older

    def _link_newest(mut self, slot: Int):
        """Put `slot`, which is on no list, at the newest end."""
        self._older[slot] = self._newest
        self._newer[slot] = _NIL
        if self._newest == _NIL:
            self._oldest = slot
        else:
            self._newer[self._newest] = slot
        self._newest = slot

    def _take(mut self, slot: Int) -> Self.K:
        """Drop the key in `slot`, which is on the list, free the slot, and
        return the key."""
        self._unlink(slot)
        self._used_bytes -= self._sizes[slot]
        var key = self._keys[slot].copy()
        _ = self._slot_of.pop(key, _NIL)
        self._free.append(slot)
        return key^
