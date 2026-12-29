# =============================================================================
# test_buffer_pool.mojo: BufferPool and PooledRegion
# =============================================================================
#
# A pool with every buffer out answers `None` to `lease()`, and keeps
# answering it; the buffer goes back only when the last of its shares drops
# (`share`, `share_as`, `share_range_as`), and the next lease is that same
# buffer; the
# pool maps `buffer_size * count` bytes once, at construction, and never
# more, however often it is leased and returned, and unmaps them when the
# last of the pool and its leases drops. Leased buffers are distinct,
# 64-byte aligned and do not share bytes; a lease outlives its pool. Sizes
# and counts that make no pool are refused before any mapping, by exact
# text, and so is a pool no address space holds.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from byte_buffer.buffer_pool import BufferPool, PooledRegion
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer
from libc.anonymous_map import AnonymousMap


def _fill(mut buf: SharedAlignedBuffer[PooledRegion], value: UInt8):
    for i in range(buf.len()):
        buf.write_u8_at(i, value)


def _all_bytes_are(buf: SharedAlignedBuffer[PooledRegion], value: UInt8) -> Bool:
    for i in range(buf.len()):
        if buf.read_u8_at(i) != value:
            return False
    return True


def _must_lease(pool: BufferPool) raises -> SharedAlignedBuffer[PooledRegion]:
    var leased = pool.lease()
    if not leased:
        raise Error("the pool had no free buffer")
    return leased.take()


def _error_of_pool(buffer_size: Int, count: Int) -> String:
    try:
        _ = BufferPool(buffer_size=buffer_size, count=count)
    except e:
        return String(e)
    return String("no error")


def test_lease_on_an_empty_pool_answers_none() raises:
    var pool = BufferPool(buffer_size=64, count=2)
    var a = pool.lease()
    var b = pool.lease()
    assert_true(Bool(a), "the first of two buffers was not leased")
    assert_true(Bool(b), "the second of two buffers was not leased")
    assert_false(Bool(pool.lease()), "a pool with every buffer out leased one")
    assert_false(Bool(pool.lease()), "a second ask of an empty pool leased one")
    # The two leases are untouched by the refusals.
    var first = a.take()
    var second = b.take()
    _fill(first, 0x11)
    _fill(second, 0x22)
    assert_false(Bool(pool.lease()), "an empty pool leased once its leases were used")
    assert_true(_all_bytes_are(first, 0x11))
    assert_true(_all_bytes_are(second, 0x22))


def test_the_last_share_returns_the_buffer() raises:
    var pool = BufferPool(buffer_size=128, count=1)
    var a = _must_lease(pool)
    _fill(a, 0x5A)
    var whole = a.share()
    var same = a.share_as[PooledRegion]()
    var window = a.share_range_as[PooledRegion](64, 64)
    assert_equal(window.len(), 64)

    _ = a^
    assert_false(Bool(pool.lease()), "the buffer came back while three shares were alive")
    _ = whole^
    assert_false(Bool(pool.lease()), "the buffer came back while two shares were alive")
    _ = same^
    assert_false(Bool(pool.lease()), "the buffer came back while a window share was alive")
    _ = window^

    var again = pool.lease()
    assert_true(Bool(again), "the last share dropped and the buffer did not come back")
    var b = again.take()
    assert_equal(b.len(), 128, "a returned buffer is leased at the pool's buffer size")
    assert_true(
        _all_bytes_are(b, 0x5A),
        "the returned buffer is not the one the shares held",
    )
    assert_false(Bool(pool.lease()), "a one-buffer pool leased two")
    _ = b^  # held until here: the refusal above is while it is leased


def _hold_all(pool: BufferPool, left: Int) raises -> Int:
    """Lease `left` more buffers, each held for the rest of the recursion,
    then ask once more; give the mapped total seen while all were out."""
    if left == 0:
        assert_false(Bool(pool.lease()), "a pool leased more buffers than its count")
        return AnonymousMap.mapped_bytes()
    var held = _must_lease(pool)
    var seen = _hold_all(pool, left - 1)
    _ = held^
    return seen


def _lease_all_and_churn(pool: BufferPool, rounds: Int) raises -> Int:
    """Lease every buffer, ask once more, return them all; `rounds` times.
    Gives the mapped total seen while every buffer was out."""
    var seen = 0
    for _ in range(rounds):
        seen = _hold_all(pool, pool.count())
    return seen


def _mapped_while_pool_alive(buffer_size: Int, count: Int) raises -> List[Int]:
    """Make a pool, lease and return through it, and give the mapped totals
    seen just after construction and while every buffer was out."""
    var pool = BufferPool(buffer_size=buffer_size, count=count)
    var after_init = AnonymousMap.mapped_bytes()
    var all_out = _lease_all_and_churn(pool, 3)
    var after_churn = AnonymousMap.mapped_bytes()
    _ = pool^  # alive until the last reading
    return [after_init, all_out, after_churn]


def test_the_pool_never_maps_more_than_its_size() raises:
    var before = AnonymousMap.mapped_bytes()
    var seen = _mapped_while_pool_alive(256, 4)
    assert_equal(seen[0], before + 256 * 4, "construction maps buffer_size * count")
    assert_equal(seen[1], before + 256 * 4, "leasing every buffer mapped more")
    assert_equal(seen[2], before + 256 * 4, "returning the buffers mapped more")
    assert_equal(
        AnonymousMap.mapped_bytes(), before, "the dropped pool left bytes mapped"
    )


def test_leases_are_distinct_aligned_and_disjoint() raises:
    var pool = BufferPool(buffer_size=192, count=3)
    var a = _must_lease(pool)
    var b = _must_lease(pool)
    var c = _must_lease(pool)
    assert_equal(pool.buffer_size(), 192)
    assert_equal(pool.count(), 3)
    assert_equal(a.len(), 192, "a lease is buffer_size bytes long")
    assert_equal(b.len(), 192, "a lease is buffer_size bytes long")
    assert_equal(c.len(), 192, "a lease is buffer_size bytes long")
    assert_true(a.is_aligned(), "a lease does not start on 64 bytes")
    assert_true(b.is_aligned(), "a lease does not start on 64 bytes")
    assert_true(c.is_aligned(), "a lease does not start on 64 bytes")
    _fill(a, 1)
    _fill(b, 2)
    _fill(c, 3)
    assert_true(_all_bytes_are(a, 1), "a lease shares bytes with another")
    assert_true(_all_bytes_are(b, 2), "a lease shares bytes with another")
    assert_true(_all_bytes_are(c, 3), "a lease shares bytes with another")


def _lease_from_a_dropped_pool(
    buffer_size: Int, count: Int
) raises -> SharedAlignedBuffer[PooledRegion]:
    var pool = BufferPool(buffer_size=buffer_size, count=count)
    var moved = pool^
    var buf = _must_lease(moved)
    _fill(buf, 0x7E)
    return buf^


def test_a_lease_outlives_its_pool() raises:
    var before = AnonymousMap.mapped_bytes()
    var buf = _lease_from_a_dropped_pool(64, 2)
    assert_equal(
        AnonymousMap.mapped_bytes(),
        before + 128,
        "the pool's mapping went while a lease was alive",
    )
    assert_true(_all_bytes_are(buf, 0x7E), "a lease lost its bytes with its pool")
    var copy = buf.share()
    _ = buf^
    assert_true(_all_bytes_are(copy, 0x7E))
    _ = copy^
    assert_equal(
        AnonymousMap.mapped_bytes(),
        before,
        "the last lease of a dropped pool left its mapping",
    )


def test_sizes_that_make_no_pool_are_refused() raises:
    var before = AnonymousMap.mapped_bytes()
    assert_equal(
        _error_of_pool(0, 4),
        "BufferPool(buffer_size=0, count=4): the buffer size must be a"
        " positive multiple of 64 bytes",
    )
    assert_equal(
        _error_of_pool(-64, 4),
        "BufferPool(buffer_size=-64, count=4): the buffer size must be a"
        " positive multiple of 64 bytes",
    )
    assert_equal(
        _error_of_pool(100, 4),
        "BufferPool(buffer_size=100, count=4): the buffer size must be a"
        " positive multiple of 64 bytes",
    )
    assert_equal(
        _error_of_pool(96, 4),
        "BufferPool(buffer_size=96, count=4): the buffer size must be a"
        " positive multiple of 64 bytes",
    )
    assert_equal(
        _error_of_pool(64, 0),
        "BufferPool(buffer_size=64, count=0): the count must be at least 1",
    )
    assert_equal(
        _error_of_pool(64, -1),
        "BufferPool(buffer_size=64, count=-1): the count must be at least 1",
    )
    assert_equal(
        _error_of_pool(1 << 20, 1 << 50),
        "BufferPool(buffer_size=1048576, count=1125899906842624):"
        " buffer_size * count does not fit in an Int",
    )
    # The first count past the limit is refused; the largest product that
    # fits passes the check and reaches the mapping, which the address space
    # refuses.
    assert_equal(
        _error_of_pool(64, Int.MAX // 64 + 1),
        "BufferPool(buffer_size=64, count=144115188075855872):"
        " buffer_size * count does not fit in an Int",
    )
    assert_true(
        _error_of_pool(64, Int.MAX // 64).startswith(
            "BufferPool(buffer_size=64, count=144115188075855871):"
            " AnonymousMap(9223372036854775744): E"
        ),
        "the largest product that fits in an Int did not reach the mapping",
    )
    assert_equal(
        AnonymousMap.mapped_bytes(), before, "a refused pool left bytes mapped"
    )


def test_a_pool_no_address_space_holds_is_refused() raises:
    var before = AnonymousMap.mapped_bytes()
    var message = _error_of_pool(1 << 30, 1 << 32)
    comptime if CompilationTarget.is_macos():
        # macOS may name the failure ENOMEM or EINVAL; the pool, the size
        # and the errno text are there either way.
        assert_true(
            message.startswith(
                "BufferPool(buffer_size=1073741824, count=4294967296):"
                " AnonymousMap(4611686018427387904): E"
            ),
            message,
        )
    else:
        assert_equal(
            message,
            "BufferPool(buffer_size=1073741824, count=4294967296):"
            " AnonymousMap(4611686018427387904): ENOMEM (errno 12)",
        )
    assert_equal(AnonymousMap.mapped_bytes(), before)


def main() raises:
    var suite = TestSuite()
    suite.test[test_lease_on_an_empty_pool_answers_none]()
    suite.test[test_the_last_share_returns_the_buffer]()
    suite.test[test_the_pool_never_maps_more_than_its_size]()
    suite.test[test_leases_are_distinct_aligned_and_disjoint]()
    suite.test[test_a_lease_outlives_its_pool]()
    suite.test[test_sizes_that_make_no_pool_are_refused]()
    suite.test[test_a_pool_no_address_space_holds_is_refused]()
    suite^.run()
