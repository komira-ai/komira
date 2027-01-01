# =============================================================================
# test_async_rwlock.mojo
# =============================================================================
# AsyncRwLock + ReadGuard + WriteGuard real-impl tests.
#
#
#
# Writer-preference; multiple-readers / single-writer. This is
# the synchronous-park form (mirrors AsyncMutex).
#
# Queued writers: `write()` is step 1 (`_write_enqueue`, set PENDING) then
# passes of step 2 (`_write_attempt`) with a park between them. The queued-
# writer cases drive those two steps by hand, one pass at a time, so the
# interleaving of two writers is fixed and no case reads the time:
#   * two writers queue, the first takes the lock, and once it releases the
#     second takes it on its next pass;
#   * the same, with a reader arriving after the first writer releases: the
#     reader is refused while the second writer is queued and holds, and
#     gets in once it released;
#   * a queued writer that made no pass while the first writer held finds a
#     reader in: its pass re-asserts PENDING, new readers are refused, the
#     reader's release wakes the writer, and the writer's next pass takes
#     the lock;
#   * a pass behind readers with PENDING already set leaves the state as it
#     was;
#   * try_write does not take the lock from a queued writer.
# One case runs a real second thread through `write()`: it parks behind a
# writer the test holds and takes the lock once the test releases it. Its
# wait for the thread is a bounded loop that raises, naming what it waited
# for, instead of hanging.
# =============================================================================

from std.ffi import external_call
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.runtime.named_thread import NamedThread, ThreadBody
from async_rt.sync.async_rwlock import AsyncRwLock, ReadGuard, WriteGuard


# -----------------------------------------------------------------------------
# Construction
# -----------------------------------------------------------------------------


def test_rwlock_construct() raises:
    """AsyncRwLock[Int].new(42); construct + destructor."""
    var l = AsyncRwLock[Int].new(42)
    assert_equal(Int(l.reader_count()), 0)
    assert_false(l.has_writer())
    assert_false(l.writer_pending())
    _ = l^


# -----------------------------------------------------------------------------
# Read-side fast paths
# -----------------------------------------------------------------------------


def test_rwlock_try_read_uncontested() raises:
    """try_read on free lock returns Some; reader_count -> 1."""
    var l = AsyncRwLock[Int].new(7)
    var maybe_g = l.try_read()
    assert_true(maybe_g.__bool__())
    assert_equal(Int(l.reader_count()), 1)
    var g = maybe_g.take()
    assert_equal(g.data(), 7)
    _ = g^
    _ = maybe_g^


def test_rwlock_read_uncontested() raises:
    """read() on free lock returns immediately."""
    var l = AsyncRwLock[Int].new(13)
    var g = l.read()
    assert_equal(Int(l.reader_count()), 1)
    assert_equal(g.data(), 13)
    _ = g^
    assert_equal(Int(l.reader_count()), 0)


def test_rwlock_multiple_readers() raises:
    """3 simultaneous read-locks; reader_count == 3."""
    var l = AsyncRwLock[Int].new(99)
    var g1 = l.read()
    var g2 = l.read()
    var g3 = l.read()
    assert_equal(Int(l.reader_count()), 3)
    assert_equal(g1.data(), 99)
    assert_equal(g2.data(), 99)
    assert_equal(g3.data(), 99)
    _ = g1^
    _ = g2^
    _ = g3^
    assert_equal(Int(l.reader_count()), 0)


# -----------------------------------------------------------------------------
# Write-side fast paths
# -----------------------------------------------------------------------------


def test_rwlock_try_write_uncontested() raises:
    """try_write on free lock returns Some; has_writer == True."""
    var l = AsyncRwLock[Int].new(0)
    var maybe_g = l.try_write()
    assert_true(maybe_g.__bool__())
    assert_true(l.has_writer())
    var g = maybe_g.take()
    assert_equal(g.data(), 0)
    _ = g^
    _ = maybe_g^
    assert_false(l.has_writer())


def test_rwlock_write_uncontested() raises:
    """write() on free lock returns immediately."""
    var l = AsyncRwLock[Int].new(0)
    var g = l.write()
    assert_true(l.has_writer())
    g.set_data(42)
    assert_equal(g.data(), 42)
    _ = g^
    assert_false(l.has_writer())


# -----------------------------------------------------------------------------
# Writer-preference enforcement
# -----------------------------------------------------------------------------


def test_rwlock_try_write_when_readers_hold() raises:
    """try_write returns None when readers hold."""
    var l = AsyncRwLock[Int].new(0)
    var rg = l.read()
    var maybe_w = l.try_write()
    assert_false(maybe_w.__bool__())
    _ = maybe_w^
    _ = rg^


def test_rwlock_try_read_when_writer_holds() raises:
    """try_read returns None when writer holds."""
    var l = AsyncRwLock[Int].new(0)
    var wg = l.write()
    var maybe_r = l.try_read()
    assert_false(maybe_r.__bool__())
    _ = maybe_r^
    _ = wg^


# -----------------------------------------------------------------------------
# Round-trip mutation
# -----------------------------------------------------------------------------


def test_rwlock_write_then_read_observes_mutation() raises:
    """Write + mutate + drop + read observes mutation."""
    var l = AsyncRwLock[Int].new(0)
    var wg = l.write()
    wg.set_data(123)
    _ = wg^
    var rg = l.read()
    assert_equal(rg.data(), 123)
    _ = rg^


# -----------------------------------------------------------------------------
# Regression tests for the destructor-ordering hazard
# -----------------------------------------------------------------------------
# Same architectural shape as the Semaphore destructor-ordering bug in
# ReadGuard's `_lock: Pointer[AsyncRwLock[T],
# lock_origin]` field (and WriteGuard's mirror), wrapped in `Optional[
# ReadGuard[T, lock_origin]]` at try_read return (and similarly for
# WriteGuard at try_write), let Mojo 0.26.3's borrow checker LOSE the
# origin propagation through Optional's payload. AOT-darwin-arm64 optimizer
# is then free to hoist the guard destructor's _shared deref above the
# AsyncRwLock's ArcPointer drop (CSE / load-hoist), and the guard reads
# freed memory on scope-end.
#
# The bug is allocator-state-dependent: surfaces when tcmalloc's per-thread
# cache reuses the freed _RwLockShared block. We do 30 iterations and
# exercise both `take()` and scope-end-drop variants for parity with the
# Semaphore regression tests.
#
# With the fix, each guard holds an ArcPointer
# clone of _RwLockShared; the guard's destructor body operates on its own
# refcount share and is decoupled from the AsyncRwLock wrapper's drop
# schedule. 3+ cycles MUST be safe.


def test_regression_rwlock_read_destructor_order_3x() raises:
    """REGRESSION. 30x construct + try_read + take + drop
    cycles. Pre-fix: bug latent on Mac (allocator-state fragile, same as
    AsyncMutex). Post-fix: clean — guard's ArcPointer clone decouples
    lifetime from wrapper.
    """
    for _ in range(30):
        var l = AsyncRwLock[Int].new(42)
        var maybe_g = l.try_read()
        assert_true(maybe_g.__bool__())
        var g = maybe_g.take()
        _ = g^
        _ = maybe_g^
        _ = l^


def test_regression_rwlock_write_destructor_order_3x() raises:
    """REGRESSION. 30x construct + try_write + take + drop
    cycles. Same trap shape as the read variant; WriteGuard takes the
    exclusive path. Post-fix: clean.
    """
    for _ in range(30):
        var l = AsyncRwLock[Int].new(7)
        var maybe_g = l.try_write()
        assert_true(maybe_g.__bool__())
        var g = maybe_g.take()
        _ = g^
        _ = maybe_g^
        _ = l^


def test_regression_rwlock_read_optional_drop_only_3x() raises:
    """REGRESSION. Optional[ReadGuard] never unwrapped —
    relies entirely on Mojo's scope-end drop scheduling. 30 iterations to
    push allocator state past tcmalloc's per-thread cache fill threshold.
    Post-fix: the ArcPointer-cloned guard is independent of the wrapper's
    drop schedule.
    """
    for _ in range(30):
        var l = AsyncRwLock[Int].new(13)
        var maybe_g = l.try_read()
        assert_true(maybe_g.__bool__())
        # Drops at scope end: maybe_g first (must run ReadGuard
        # destructor → fetch_sub on _state), then l.
        _ = maybe_g^
        _ = l^


def test_regression_rwlock_interleaved_read_write_3x() raises:
    """REGRESSION. Interleave ReadGuard + WriteGuard
    destructors across cycles. Different drop body shapes in adjacent
    cycles maximize the chance of CSE-induced UAF if guard lifetime
    were still wrapper-coupled. Post-fix: clean.
    """
    for _ in range(30):
        var l = AsyncRwLock[Int].new(0)
        # Read cycle.
        var rg = l.read()
        assert_equal(Int(l.reader_count()), 1)
        _ = rg^
        # Write cycle.
        var wg = l.write()
        wg.set_data(99)
        assert_equal(wg.data(), 99)
        _ = wg^
        _ = l^


# -----------------------------------------------------------------------------
# Queued writers
# -----------------------------------------------------------------------------


def test_rwlock_second_queued_writer_acquires_after_first_releases() raises:
    """Writers A and B both queue (PENDING is one bit for both). A's pass
    takes the lock; B's pass is refused while A holds. Once A releases, B's
    next pass takes the lock."""
    var l = AsyncRwLock[Int].new(0)
    l._write_enqueue()  # writer A
    l._write_enqueue()  # writer B
    var maybe_a = l._write_attempt()
    assert_true(maybe_a.__bool__())
    var a = maybe_a.take()
    assert_true(l.has_writer())
    assert_false(l._write_attempt().__bool__())
    a.set_data(1)
    _ = a^
    assert_false(l.has_writer())
    var maybe_b = l._write_attempt()
    assert_true(maybe_b.__bool__())
    var b = maybe_b.take()
    assert_true(l.has_writer())
    assert_false(l.writer_pending())
    assert_equal(b.data(), 1)
    _ = b^
    assert_false(l.has_writer())
    assert_false(l.writer_pending())
    assert_equal(Int(l.reader_count()), 0)
    _ = maybe_a^
    _ = maybe_b^
    _ = l^


def test_rwlock_reader_waits_for_queued_writer_after_first_writer_releases() raises:
    """A and B queue, A takes the lock, B's pass is refused. After A
    releases, B is still queued: a reader arriving then is refused, B's
    next pass takes the lock, the reader is refused while B holds, and
    gets in once B released."""
    var l = AsyncRwLock[Int].new(0)
    l._write_enqueue()  # writer A
    l._write_enqueue()  # writer B
    var maybe_a = l._write_attempt()
    assert_true(maybe_a.__bool__())
    var a = maybe_a.take()
    assert_false(l._write_attempt().__bool__())
    _ = a^
    assert_true(l.writer_pending())
    assert_false(l.try_read().__bool__())
    assert_equal(Int(l.reader_count()), 0)
    var maybe_b = l._write_attempt()
    assert_true(maybe_b.__bool__())
    var b = maybe_b.take()
    assert_false(l.try_read().__bool__())
    b.set_data(2)
    _ = b^
    var maybe_r = l.try_read()
    assert_true(maybe_r.__bool__())
    var r = maybe_r.take()
    assert_equal(r.data(), 2)
    assert_equal(Int(l.reader_count()), 1)
    _ = r^
    _ = maybe_a^
    _ = maybe_b^
    _ = maybe_r^
    _ = l^


def test_rwlock_queued_writer_reasserts_pending_behind_reader() raises:
    """A and B queue and A takes the lock; B makes no pass while A holds.
    A releases, and a reader gets in before B's next pass. That pass is
    refused, and it sets PENDING again: a new reader is refused, the
    reader's release wakes the writers (the wake generation moves), and
    B's next pass takes the lock."""
    var l = AsyncRwLock[Int].new(0)
    l._write_enqueue()  # writer A
    l._write_enqueue()  # writer B
    var maybe_a = l._write_attempt()
    assert_true(maybe_a.__bool__())
    var a = maybe_a.take()
    _ = a^
    var maybe_r = l.try_read()
    assert_true(maybe_r.__bool__())
    var r = maybe_r.take()
    assert_false(l._write_attempt().__bool__())
    assert_true(l.writer_pending())
    assert_equal(Int(l.reader_count()), 1)
    assert_false(l.try_read().__bool__())
    var gen_before = l._shared[]._wake_gen[].load()
    _ = r^
    assert_equal(l._shared[]._wake_gen[].load(), gen_before + Int32(1))
    var maybe_b = l._write_attempt()
    assert_true(maybe_b.__bool__())
    var b = maybe_b.take()
    assert_true(l.has_writer())
    _ = b^
    _ = maybe_a^
    _ = maybe_r^
    _ = maybe_b^
    _ = l^


def test_rwlock_write_attempt_behind_reader_with_pending_keeps_state() raises:
    """A queued writer's pass behind a reader, with PENDING already set,
    is refused and changes nothing: one reader, PENDING set, no writer."""
    var l = AsyncRwLock[Int].new(0)
    var maybe_r = l.try_read()
    assert_true(maybe_r.__bool__())
    var r = maybe_r.take()
    l._write_enqueue()
    assert_false(l._write_attempt().__bool__())
    assert_equal(Int(l.reader_count()), 1)
    assert_true(l.writer_pending())
    assert_false(l.has_writer())
    _ = r^
    var maybe_w = l._write_attempt()
    assert_true(maybe_w.__bool__())
    _ = maybe_w^
    _ = maybe_r^
    _ = l^


def test_rwlock_try_write_refused_while_writer_queued() raises:
    """With no holder but a writer queued (PENDING only), try_write is
    refused and leaves PENDING for the queued writer, whose pass then takes
    the lock."""
    var l = AsyncRwLock[Int].new(0)
    l._write_enqueue()
    assert_false(l.try_write().__bool__())
    assert_true(l.writer_pending())
    assert_false(l.has_writer())
    var maybe_w = l._write_attempt()
    assert_true(maybe_w.__bool__())
    _ = maybe_w^
    _ = l^


comptime _SPIN_LIMIT = 100_000_000


def _yield():
    _ = external_call["sched_yield", Int32]()


struct _WriterBody(ThreadBody):
    """Calls `write()` on its own wrapper of the test's lock, records the
    value it found and stores 2."""

    var lock: AsyncRwLock[Int]
    var seen: Int

    def __init__(out self, lock: AsyncRwLock[Int]):
        self.lock = AsyncRwLock[Int](_shared=lock._shared)
        self.seen = -1

    def run(mut self) raises:
        var g = self.lock.write()
        self.seen = g.data()
        g.set_data(2)
        _ = g^


def test_rwlock_writer_thread_parked_behind_writer_acquires() raises:
    """The test holds the write lock; a second thread's `write()` queues
    behind it. Once the test releases, the thread takes the lock, sees the
    test's value and stores its own."""
    var l = AsyncRwLock[Int].new(0)
    var a = l.write()
    var thread = NamedThread[_WriterBody]("js-rwlock-w", _WriterBody(l))
    var queued = False
    for _ in range(_SPIN_LIMIT):
        if l.writer_pending():
            queued = True
            break
        _yield()
    if not queued:
        raise Error("hang guard: the thread's write() never queued")
    a.set_data(1)
    _ = a^
    var body = thread.join()
    assert_equal(body.seen, 1)
    assert_false(l.has_writer())
    var maybe_r = l.try_read()
    assert_true(maybe_r.__bool__())
    assert_equal(maybe_r.take().data(), 2)
    _ = maybe_r^
    _ = body^
    _ = l^


# -----------------------------------------------------------------------------
# Top-level driver
# -----------------------------------------------------------------------------


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
