# =============================================================================
# async_rt.work_stealing.shared_reactor — the shared reactor and its
# registration table
# =============================================================================
# docs/design/work_stealing_runtime.md, "I/O: one shared reactor". The
# work-stealing runtime has one reactor: one epoll set (kqueue on macOS), one
# registration table, and the driver, a try-lock. No worker owns it. Whoever
# holds the driver may poll the set (worker.mojo says who does, and when).
#
# The registration table is a fixed array of `max_registrations` entries,
# made at start. Free entries are kept on a stack under a lock. A full table
# makes `register` raise with `RegistrationLimitError`'s message.
#
# Each entry has one atomic 64-bit entry word:
#
#   bits  0-15   readiness tick: one more at each event; it wraps
#   bits 16-19   readiness: READY_READ, READY_WRITE, READY_HUP, READY_ERROR
#   bits 20-21   state: FREE, ACTIVE, or FILLING (a completion entry whose
#                result is being written)
#   bits 32-63   generation: one more each time the entry is freed
#
# Every change to the word is one compare-and-swap of the whole word, so a
# generation check and a change of state are never split. An entry also has
# two waiter fields, one for read and one for write. Each holds the waiter
# token of a parked task (step_io.mojo), or 0. A waiter field is one atomic
# word: an event takes a waiter with one compare-and-swap to 0, and a park
# that gives up clears its own token with one compare-and-swap.
#
# A descriptor is registered once, edge-triggered, for read and write
# (EPOLLET; EV_CLEAR on kqueue), under its op id, which is the kernel
# cookie: OP_ID_ALLOC_BASE + (generation << 24 | entry index). The base keeps
# op ids apart from the cookies of the per-core `Reactor`.
#
# A read (a write is the same with the write bits), "The cross-worker
# protocol for parking":
#
#   try    `try_read` reads the entry word and keeps its tick, then reads
#          from the descriptor. An edge that comes during the call moves the
#          tick.
#   park   on EAGAIN, `park_read` stores the task's token in the read waiter
#          field, then clears the read bit with one compare-and-swap only if
#          the tick is still the one `try_read` kept. If the tick moved, an
#          edge came between the EAGAIN and the park: it clears its token
#          and returns False, and the step tries the read again.
#   event  the driver holder decodes the entry index and generation from
#          the cookie. With one compare-and-swap it checks the generation and
#          the ACTIVE state, sets the ready bits and adds 1 to the tick. An
#          event for another generation (the entry was freed, and perhaps
#          taken again) is dropped. Then it takes the read waiter if the read
#          bit came, the write waiter if the write bit came, and both on a
#          hang-up or an error, and hands their tokens to the caller, who
#          wakes the tasks.
#   free   dropping the `Registration` removes the descriptor from the set,
#          then frees the entry with a compare-and-swap that sets FREE and
#          adds 1 to the generation. The descriptor's owner closes it after
#          that, never before.
#
# A completion entry (`_Completion`) is an entry with no descriptor, for a
# wait whose result comes from another thread: the blocking pool
# (blocking_pool.mojo). The producer moves it from ACTIVE to FILLING with a
# compare-and-swap that also checks the generation (`_fill_begin`), writes
# the result, then sets ACTIVE with READY_READ, "result ready", one more tick
# (`_fill_end`), and takes the read waiter. A compare-and-swap that fails
# means the entry was freed, and perhaps taken again: the producer drops the
# result. Freeing an entry waits while it is FILLING, so a result never lands
# in an entry that has a new owner.
#
# The posted list: a producer that is no worker, or knows no task type, posts
# an entry's index for a worker to wake its waiter (waits.mojo). An entry's
# posted flag keeps it on the list at most once, so the list, made at start,
# never holds more than `max_registrations` indices.
#
# The cooperative budget: a try that does not get EAGAIN spends one unit of
# the step's `StepIo`; a try made with the budget spent does not run and
# reports IO_YIELD.
#
# The reactor's state also holds its one timer wheel, behind the timer lock,
# and `next_wake`, the time the driver will wake; timers.mojo has the timers
# (`Timer`), which take entries of this table, and the driver's turn.
#
# Ownership. `SharedReactor` and `Registration` reach the reactor's state
# through their own `ArcPointer` shares. The epoll set, the wake channel and
# the table are freed with the last share, so a registration that outlives
# the runtime still deregisters from a live set.
# =============================================================================

from std.memory import (
    ArcPointer,
    OwnedPointer,
)
from std.memory.alloc import unsafe_alloc
from std.sys.info import CompilationTarget

from atomic_alias import (
    AtomicI64,
    AtomicU64,
)
from clock.clock import now_ns
from containers.slab import Slab
from sync import SpinMutex

from async_rt.reactor.epoll_subsystem import (
    EPOLLERR,
    EPOLLET,
    EPOLLHUP,
    EPOLLIN,
    EPOLLOUT,
    EpollEvent,
    epoll_close,
    epoll_create_v1,
    epoll_ctl_add,
    epoll_ctl_del,
    epoll_wait_decode,
)
from async_rt.reactor.kqueue_subsystem import (
    EV_EOF,
    EV_ERROR,
    EVFILT_READ,
    EVFILT_USER,
    EVFILT_WRITE,
    KEvent,
    OP_ID_WAKE_USER,
    kevent_deregister,
    kevent_register,
    kevent_register_user_wake,
    kevent_user_wake,
    kevent_wait_decode,
    kqueue_close,
    kqueue_create,
)
from async_rt.reactor.reactor import OP_ID_ALLOC_BASE
from async_rt.reactor.socket_io import (
    try_io_accept,
    try_io_read,
    try_io_write,
)
from async_rt.runtime.wake_primitives import (
    OP_ID_WAKE_EVENTFD,
    close_eventfd,
    cpu_pause,
    create_eventfd,
    drain_eventfd,
    write_eventfd,
)
from async_rt.timer.timer_wheel import TimerWheel
from async_rt.work_stealing.step_io import StepIo


# -----------------------------------------------------------------------------
# Readiness, and what a try reports.
# -----------------------------------------------------------------------------


comptime READY_READ: UInt64 = 1
comptime READY_WRITE: UInt64 = 2
comptime READY_HUP: UInt64 = 4
comptime READY_ERROR: UInt64 = 8

comptime IO_READY: UInt8 = 0
"""The call ran: `bytes()` were read or written (a read of 0 bytes: the peer
closed its end)."""
comptime IO_WOULD_BLOCK: UInt8 = 1
"""EAGAIN: park with this attempt, or try again if the park refuses."""
comptime IO_YIELD: UInt8 = 2
"""The step's budget is spent and the call did not run: return YIELDED."""
comptime IO_ERROR: UInt8 = 3
"""The call failed with `errno()`."""


struct IoAttempt(Copyable, ImplicitlyCopyable, Movable):
    """What one `try_read`, `try_write` or `try_accept` did. An attempt that
    would block keeps the readiness tick read before the call, for
    `park_read` or `park_write`."""

    var _kind: UInt8
    var _value: Int64
    var _tick: UInt16

    def __init__(out self, kind: UInt8, value: Int64, tick: UInt16):
        self._kind = kind
        self._value = value
        self._tick = tick

    def kind(self) -> UInt8:
        """One of the `IO_*` values."""
        return self._kind

    def bytes(self) -> Int:
        """The bytes read or written, when the kind is IO_READY; else 0."""
        return Int(self._value) if self._kind == IO_READY else 0

    def errno(self) -> Int32:
        """The call's errno, when the kind is IO_ERROR; else 0."""
        return Int32(self._value) if self._kind == IO_ERROR else Int32(0)

    def accepted_fd(self) -> Int32:
        """The new descriptor of a `try_accept` whose kind is IO_READY; else
        -1. The caller owns it."""
        return Int32(self._value) if self._kind == IO_READY else Int32(-1)


struct RegistrationLimitError(Copyable, Movable, Writable):
    """The registration table is full: `max_registrations` entries are in
    use. `SharedReactor.register` raises with this error's message, and so
    does `BlockingPool.spawn_blocking` (blocking_pool.mojo), whose completion
    entry is one of the table's."""

    var max_registrations: Int

    def __init__(out self, max_registrations: Int):
        self.max_registrations = max_registrations

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "work-stealing runtime: registration limit reached"
            " (max_registrations=",
            self.max_registrations,
            ")",
        )


# -----------------------------------------------------------------------------
# The entry word.
# -----------------------------------------------------------------------------


comptime MAX_REGISTRATIONS: Int = 1 << 24
"""The most entries a table may have: an op id holds the entry index in 24
bits."""

comptime _INDEX_BITS: UInt64 = 24
comptime _INDEX_MASK: UInt64 = (UInt64(1) << _INDEX_BITS) - 1
comptime _TICK_MASK: UInt64 = 0xFFFF
comptime _READY_SHIFT: UInt64 = 16
comptime _READY_MASK: UInt64 = 0xF
comptime _STATE_SHIFT: UInt64 = 20
comptime _STATE_MASK: UInt64 = 0x3
comptime _GEN_SHIFT: UInt64 = 32
comptime _GEN_MASK: UInt64 = 0xFFFF_FFFF
comptime _FREE: UInt64 = 0
comptime _ACTIVE: UInt64 = 1
comptime _FILLING: UInt64 = 2


def _tick(word: UInt64) -> UInt16:
    return UInt16(word & _TICK_MASK)


def _readiness(word: UInt64) -> UInt64:
    return (word >> _READY_SHIFT) & _READY_MASK


def _entry_state(word: UInt64) -> UInt64:
    return (word >> _STATE_SHIFT) & _STATE_MASK


def _generation(word: UInt64) -> UInt64:
    return word >> _GEN_SHIFT


def _pack(generation: UInt64, state: UInt64, readiness: UInt64, tick: UInt64) -> UInt64:
    return (
        ((generation & _GEN_MASK) << _GEN_SHIFT)
        | ((state & _STATE_MASK) << _STATE_SHIFT)
        | ((readiness & _READY_MASK) << _READY_SHIFT)
        | (tick & _TICK_MASK)
    )


def _with_event(word: UInt64, ready: UInt64) -> UInt64:
    """The word after an event: the ready bits added, the tick one more."""
    return _pack(
        _generation(word),
        _entry_state(word),
        _readiness(word) | ready,
        UInt64(_tick(word)) + 1,
    )


def _op_id(generation: UInt64, index: Int) -> Int64:
    return OP_ID_ALLOC_BASE + Int64((generation << _INDEX_BITS) | UInt64(index))


struct _Entry(Movable):
    """One entry of the table. Each word is its own allocation, as an atomic
    cannot be a direct field of a movable struct. A new entry is a free
    entry of generation 0 with no waiter."""

    var word: OwnedPointer[AtomicU64]
    var read_waiter: OwnedPointer[AtomicU64]
    var write_waiter: OwnedPointer[AtomicU64]
    # 1 while the entry's index is on the posted list; only a drain clears it.
    var posted: OwnedPointer[AtomicU64]

    def __init__(out self):
        self.word = _new_u64()
        self.read_waiter = _new_u64()
        self.write_waiter = _new_u64()
        self.posted = _new_u64()


def _take_waiter(mut field: AtomicU64, mut woken: List[UInt64]):
    """Move the token in `field`, if any, to `woken`."""
    while True:
        var token = field.load()
        if token == UInt64(0):
            return
        var expected = token
        if field.compare_exchange(expected, UInt64(0)):
            woken.append(token)
            return


def _clear_own_waiter(mut field: AtomicU64, token: UInt64):
    """Clear `field` if it still holds `token`; an event may have taken it."""
    var expected = token
    _ = field.compare_exchange(expected, UInt64(0))


# -----------------------------------------------------------------------------
# The reactor's state.
# -----------------------------------------------------------------------------


# The cookie of the wake channel: the eventfd on Linux, the EVFILT_USER event
# on macOS (whose trigger always carries OP_ID_WAKE_USER).
comptime _WAKE_COOKIE: UInt64 = UInt64(OP_ID_WAKE_EVENTFD)
comptime _WAKE_IDENT: UInt64 = 0

# The driver word when no one holds the driver.
comptime DRIVER_FREE: Int = -1


def _new_u64() -> OwnedPointer[AtomicU64]:
    var raw = unsafe_alloc[AtomicU64](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicU64 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it.
    raw[] = AtomicU64(UInt64(0))
    return OwnedPointer[AtomicU64](unsafe_from_raw_pointer=raw)


def _new_i64(value: Int64) -> OwnedPointer[AtomicI64]:
    var raw = unsafe_alloc[AtomicI64](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI64 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it.
    raw[] = AtomicI64(value)
    return OwnedPointer[AtomicI64](unsafe_from_raw_pointer=raw)


def _open_poll_set() raises -> Int32:
    """A new epoll set with an eventfd in it for waking the driver (Linux),
    or a new kqueue with an EVFILT_USER event (macOS). Returns the set's
    descriptor; on Linux `_open_wake_channel` gives the eventfd."""
    comptime if CompilationTarget.is_macos():
        var kq = kqueue_create()
        try:
            kevent_register_user_wake(kq, _WAKE_IDENT, UInt64(OP_ID_WAKE_USER))
        except e:
            kqueue_close(kq)
            raise Error(String(e))
        return kq
    else:
        return epoll_create_v1()


def _open_wake_channel(poll_fd: Int32) raises -> Int32:
    """The eventfd that wakes a driver waiting in `poll_fd` (Linux); -1 on
    macOS, where the channel is the kqueue's own EVFILT_USER event."""
    comptime if CompilationTarget.is_macos():
        _ = poll_fd
        return Int32(-1)
    else:
        var efd = create_eventfd()
        try:
            epoll_ctl_add(poll_fd, efd, EPOLLIN, _WAKE_COOKIE)
        except e:
            close_eventfd(efd)
            raise Error(String(e))
        return efd


def _close_poll_set(poll_fd: Int32, wake_fd: Int32):
    comptime if CompilationTarget.is_macos():
        _ = wake_fd
        kqueue_close(poll_fd)
    else:
        close_eventfd(wake_fd)
        epoll_close(poll_fd)


def _kernel_add(poll_fd: Int32, fd: Int32, cookie: UInt64) raises:
    """Add `fd` to the set, edge-triggered for read and write."""
    comptime if CompilationTarget.is_macos():
        kevent_register(poll_fd, fd, EVFILT_READ, cookie, edge_triggered=True)
        try:
            kevent_register(poll_fd, fd, EVFILT_WRITE, cookie, edge_triggered=True)
        except e:
            kevent_deregister(poll_fd, fd, EVFILT_READ)
            raise Error(String(e))
    else:
        epoll_ctl_add(poll_fd, fd, EPOLLIN | EPOLLOUT | EPOLLET, cookie)


def _kernel_del(poll_fd: Int32, fd: Int32):
    """Remove `fd` from the set. A descriptor that is not in it (already
    closed by its owner) is not an error: the kernel dropped it."""
    comptime if CompilationTarget.is_macos():
        kevent_deregister(poll_fd, fd, EVFILT_READ)
        kevent_deregister(poll_fd, fd, EVFILT_WRITE)
    else:
        try:
            epoll_ctl_del(poll_fd, fd)
        except:
            pass


def _epoll_readiness(events: UInt32) -> UInt64:
    var ready = UInt64(0)
    if (events & EPOLLIN) != UInt32(0):
        ready |= READY_READ
    if (events & EPOLLOUT) != UInt32(0):
        ready |= READY_WRITE
    if (events & EPOLLHUP) != UInt32(0):
        ready |= READY_HUP
    if (events & EPOLLERR) != UInt32(0):
        ready |= READY_ERROR
    return ready


def _kqueue_readiness(ev: KEvent) -> UInt64:
    var ready = UInt64(0)
    if ev.filter == EVFILT_READ:
        ready |= READY_READ
    elif ev.filter == EVFILT_WRITE:
        ready |= READY_WRITE
    if (ev.flags & EV_EOF) != UInt16(0):
        ready |= READY_HUP
    if (ev.flags & EV_ERROR) != UInt16(0):
        ready |= READY_ERROR
    return ready


struct _ReactorState(Movable, Deinitable):
    """What every share of one shared reactor reaches. Every size is fixed
    when it is made."""

    var poll_fd: Int32
    var wake_fd: Int32
    var max_registrations: Int
    var entries: Slab[_Entry]
    var free_lock: SpinMutex
    # Touched only under `free_lock`: the free entries, the next to take
    # last.
    var free: List[Int]
    # The driver: DRIVER_FREE, or who holds it (worker.mojo).
    var driver: OwnedPointer[AtomicI64]
    var registrations: OwnedPointer[AtomicI64]
    var refused: OwnedPointer[AtomicI64]
    var polls: OwnedPointer[AtomicI64]
    var events: OwnedPointer[AtomicI64]
    # The buffers of a poll, used only by the driver's holder.
    var epoll_events: List[EpollEvent]
    var kqueue_events: List[KEvent]
    # The timer lock, and what it guards (timers.mojo): the timer wheel, on
    # the monotonic clock from the time the reactor was made; the time the
    # driver will wake, `Int64.MAX` while no timer is set; and the entries
    # cancelled on the wheel since it last dropped them.
    var timer_lock: SpinMutex
    var wheel: TimerWheel
    var next_wake: Int64
    var cancelled: Int
    # The posted list (waits.mojo), touched only under `posted_lock`, and its
    # length, also written only under the lock.
    var posted_lock: SpinMutex
    var posted: List[Int]
    var posted_len: OwnedPointer[AtomicI64]

    def __init__(
        out self, poll_fd: Int32, wake_fd: Int32, max_registrations: Int
    ):
        self.poll_fd = poll_fd
        self.wake_fd = wake_fd
        self.max_registrations = max_registrations
        self.entries = Slab[_Entry].with_capacity(max_registrations)
        for _ in range(max_registrations):
            self.entries.append(_Entry())
        self.free_lock = SpinMutex()
        self.free = List[Int](capacity=max_registrations)
        for i in range(max_registrations):
            self.free.append(max_registrations - 1 - i)
        self.driver = _new_i64(Int64(DRIVER_FREE))
        self.registrations = _new_i64(Int64(0))
        self.refused = _new_i64(Int64(0))
        self.polls = _new_i64(Int64(0))
        self.events = _new_i64(Int64(0))
        self.epoll_events = List[EpollEvent](capacity=64)
        self.kqueue_events = List[KEvent](capacity=64)
        self.timer_lock = SpinMutex()
        self.wheel = TimerWheel(Int64(now_ns()))
        self.next_wake = Int64.MAX
        self.cancelled = 0
        self.posted_lock = SpinMutex()
        self.posted = List[Int](capacity=max_registrations)
        self.posted_len = _new_i64(Int64(0))

    def __deinit__(deinit self):
        _close_poll_set(self.poll_fd, self.wake_fd)


def _take_entry(mut state: ArcPointer[_ReactorState]) raises -> Int:
    """Take a free entry and make it ACTIVE; returns its index. Raises with
    `RegistrationLimitError`'s message, and counts the refusal, when every
    entry is in use."""
    state[].free_lock.lock()
    var taken = state[].free.pop() if len(state[].free) > 0 else -1
    state[].free_lock.unlock()
    if taken < 0:
        _ = state[].refused[].fetch_add(Int64(1))
        raise Error(String(RegistrationLimitError(state[].max_registrations)))
    ref entry = state[].entries.get_mut_interior(taken)
    while True:
        var cur = entry.word[].load()
        var expected = cur
        if entry.word[].compare_exchange(
            expected, _pack(_generation(cur), _ACTIVE, UInt64(0), UInt64(_tick(cur)))
        ):
            return taken


def _entry_generation(state: ArcPointer[_ReactorState], index: Int) -> UInt64:
    """The generation of entry `index` now."""
    return _generation(state[].entries.get_mut_interior(index).word[].load())


def _release_entry(mut state: ArcPointer[_ReactorState], index: Int):
    """Free entry `index`: FREE, the next generation, no readiness and no
    waiter; then back on the free stack. Waits while the entry is FILLING:
    a producer that has begun to write a result ends its write first."""
    ref entry = state[].entries.get_mut_interior(index)
    while True:
        var cur = entry.word[].load()
        if _entry_state(cur) == _FILLING:
            cpu_pause()
            continue
        var next = _pack(_generation(cur) + 1, _FREE, UInt64(0), UInt64(_tick(cur)))
        var expected = cur
        if entry.word[].compare_exchange(expected, next):
            break
    entry.read_waiter[].store(UInt64(0))
    entry.write_waiter[].store(UInt64(0))
    state[].free_lock.lock()
    state[].free.append(index)
    state[].free_lock.unlock()


def _dispatch_event(
    mut state: ArcPointer[_ReactorState],
    cookie: UInt64,
    ready: UInt64,
    mut woken: List[UInt64],
) -> Bool:
    """Apply one event to its entry and move the waiters it wakes to
    `woken`. False, and no change, when the cookie names no live entry: an
    entry of another generation, a free entry, or no entry at all."""
    var base = UInt64(OP_ID_ALLOC_BASE)
    if cookie < base:
        return False
    var id = cookie - base
    var index = Int(id & _INDEX_MASK)
    var generation = id >> _INDEX_BITS
    if index >= state[].max_registrations or generation > _GEN_MASK:
        return False
    ref entry = state[].entries.get_mut_interior(index)
    while True:
        var cur = entry.word[].load()
        if _generation(cur) != generation or _entry_state(cur) != _ACTIVE:
            return False
        var expected = cur
        if entry.word[].compare_exchange(expected, _with_event(cur, ready)):
            break
    var both = (ready & (READY_HUP | READY_ERROR)) != UInt64(0)
    if both or (ready & READY_READ) != UInt64(0):
        _take_waiter(entry.read_waiter[], woken)
    if both or (ready & READY_WRITE) != UInt64(0):
        _take_waiter(entry.write_waiter[], woken)
    return True


# -----------------------------------------------------------------------------
# SharedReactor
# -----------------------------------------------------------------------------


struct SharedReactor(Movable):
    """A handle to the shared reactor of a work-stealing runtime
    (`WorkStealingRuntime.reactor()`): its epoll set (kqueue on macOS) and
    its registration table. `clone` makes another handle; any thread may
    register through its own.

    The driver (who polls the set) belongs to the runtime's workers; the
    methods that take and use it are private to the runtime."""

    var _state: ArcPointer[_ReactorState]

    def __init__(out self, *, max_registrations: Int) raises:
        """A reactor with a table of `max_registrations` entries, made now.
        Raises for a size outside `[1, MAX_REGISTRATIONS]`, and when the
        epoll set (kqueue) or its wake channel cannot be made."""
        if max_registrations < 1 or max_registrations > MAX_REGISTRATIONS:
            raise Error(
                "work-stealing runtime: max_registrations must be in [1, "
                + String(MAX_REGISTRATIONS)
                + "] (max_registrations="
                + String(max_registrations)
                + ")"
            )
        var poll_fd = _open_poll_set()
        var wake_fd: Int32
        try:
            wake_fd = _open_wake_channel(poll_fd)
        except e:
            _close_poll_set(poll_fd, Int32(-1))
            raise Error(String(e))
        self._state = ArcPointer[_ReactorState](
            _ReactorState(poll_fd, wake_fd, max_registrations)
        )

    def __init__(out self, *, var state: ArcPointer[_ReactorState]):
        self._state = state^

    def clone(self) -> Self:
        return Self(state=ArcPointer[_ReactorState](copy=self._state))

    def register(mut self, fd: Int32) raises -> Registration:
        """Register `fd`, a socket or a pipe the caller owns, for as long as
        the returned `Registration` lives. Drop the registration before
        closing `fd`.

        Raises with `RegistrationLimitError`'s message when every entry is
        in use, and with `work-stealing runtime: registering descriptor
        <fd> failed: ...` when the kernel refuses `fd`; neither takes an
        entry."""
        var taken = _take_entry(self._state)
        var generation = _entry_generation(self._state, taken)
        var op_id = _op_id(generation, taken)
        try:
            _kernel_add(self._state[].poll_fd, fd, UInt64(op_id))
        except e:
            _release_entry(self._state, taken)
            raise Error(
                "work-stealing runtime: registering descriptor "
                + String(fd)
                + " failed: "
                + String(e)
            )
        _ = self._state[].registrations[].fetch_add(Int64(1))
        return Registration(
            ArcPointer[_ReactorState](copy=self._state), taken, generation, fd
        )

    # -- for the runtime ------------------------------------------------------

    def _take_completion(mut self) raises -> _Completion:
        """A completion entry, ACTIVE with no result, for as long as the
        returned `_Completion` lives. Raises with `RegistrationLimitError`'s
        message when every entry is in use."""
        var taken = _take_entry(self._state)
        _ = self._state[].registrations[].fetch_add(Int64(1))
        return _Completion(
            ArcPointer[_ReactorState](copy=self._state),
            taken,
            _entry_generation(self._state, taken),
        )

    def _fill_begin(mut self, index: Int, generation: UInt64) -> Bool:
        """Begin to write the result of completion entry `index`: ACTIVE to
        FILLING with one compare-and-swap, if the entry is still of
        `generation`. False, and no change, when it was freed (and perhaps
        taken again): the result is dropped. The caller writes the result,
        then calls `_fill_end`, with no wait in between."""
        ref entry = self._state[].entries.get_mut_interior(index)
        while True:
            var cur = entry.word[].load()
            if _generation(cur) != generation or _entry_state(cur) != _ACTIVE:
                return False
            var expected = cur
            if entry.word[].compare_exchange(
                expected,
                _pack(generation, _FILLING, _readiness(cur), UInt64(_tick(cur))),
            ):
                return True

    def _fill_end(mut self, index: Int, mut woken: List[UInt64]):
        """End the write `_fill_begin` began: ACTIVE with READY_READ and one
        more tick, then move the read waiter's token, if any, to `woken`.

        The bit is set before the token is taken, so a park that stores its
        token first sees the bit, or leaves the token for this call. The
        owner may free the entry, and another task take it and park, between
        the two: the token taken is then the new owner's, whose wake finds
        nothing new, and its step polls and parks again, as after any wake
        that comes while nothing is ready."""
        ref entry = self._state[].entries.get_mut_interior(index)
        while True:
            var cur = entry.word[].load()
            var next = _pack(
                _generation(cur),
                _ACTIVE,
                _readiness(cur) | READY_READ,
                UInt64(_tick(cur)) + 1,
            )
            var expected = cur
            if entry.word[].compare_exchange(expected, next):
                break
        _take_waiter(entry.read_waiter[], woken)

    def _try_take_driver(mut self, holder: Int) -> Bool:
        """Take the driver for `holder` if no one holds it."""
        var expected = Int64(DRIVER_FREE)
        return self._state[].driver[].compare_exchange(expected, Int64(holder))

    def _release_driver(mut self):
        self._state[].driver[].store(Int64(DRIVER_FREE))

    def _driver_holder(self) -> Int:
        return Int(self._state[].driver[].load())

    def _wake_driver(mut self):
        """End the wait of whoever waits in the driver, or make its next
        wait return at once."""
        comptime if CompilationTarget.is_macos():
            kevent_user_wake(self._state[].poll_fd, _WAKE_IDENT)
        else:
            write_eventfd(self._state[].wake_fd)

    def _poll(mut self, timeout_ms: Int32, mut woken: List[UInt64]) raises -> Int:
        """One poll of the set, for the driver's holder only: wait up to
        `timeout_ms` (-1: no limit) for events, apply each to its entry, and
        move the tokens of the waiters they wake to `woken`. Returns the
        events of registrations (a wake of the driver is not one). Raises
        when the poll itself fails."""
        _ = self._state[].polls[].fetch_add(Int64(1))
        var count = 0
        comptime if CompilationTarget.is_macos():
            var timeout_us = Int64(-1)
            if timeout_ms >= 0:
                timeout_us = Int64(timeout_ms) * 1000
            var n = kevent_wait_decode(
                self._state[].poll_fd, self._state[].kqueue_events, timeout_us
            )
            for i in range(n):
                var ev = self._state[].kqueue_events[i]
                if ev.filter == EVFILT_USER:
                    continue
                count += 1
                _ = _dispatch_event(
                    self._state, ev.udata, _kqueue_readiness(ev), woken
                )
        else:
            var n = epoll_wait_decode(
                self._state[].poll_fd, self._state[].epoll_events, timeout_ms
            )
            for i in range(n):
                var ev = self._state[].epoll_events[i]
                if ev.data == _WAKE_COOKIE:
                    drain_eventfd(self._state[].wake_fd)
                    continue
                count += 1
                _ = _dispatch_event(
                    self._state, ev.data, _epoll_readiness(ev.events), woken
                )
        _ = self._state[].events[].fetch_add(Int64(count))
        return count

    def _dispatch(
        mut self, cookie: UInt64, ready: UInt64, mut woken: List[UInt64]
    ) -> Bool:
        """Apply one decoded event, as a poll does (`_dispatch_event`)."""
        return _dispatch_event(self._state, cookie, ready, woken)

    def _registrations(self) -> Int:
        return Int(self._state[].registrations[].load())

    def _refused(self) -> Int:
        return Int(self._state[].refused[].load())

    def _polls(self) -> Int:
        return Int(self._state[].polls[].load())

    def _events(self) -> Int:
        return Int(self._state[].events[].load())


# -----------------------------------------------------------------------------
# Registration
# -----------------------------------------------------------------------------


struct Registration(Movable):
    """One descriptor's entry in the registration table, from `register`
    until it is dropped. The socket object that owns the descriptor owns its
    registration, not a task: a task fills a waiter field while it is
    parked, and a socket split into a read half and a write half has one
    entry with a waiter for each.

    Dropping it removes the descriptor from the set and frees the entry; the
    owner closes the descriptor after that, never before."""

    var _state: ArcPointer[_ReactorState]
    var _index: Int
    var _generation: UInt64
    var _fd: Int32

    def __init__(
        out self,
        var state: ArcPointer[_ReactorState],
        index: Int,
        generation: UInt64,
        fd: Int32,
    ):
        self._state = state^
        self._index = index
        self._generation = generation
        self._fd = fd

    def __deinit__(deinit self):
        _kernel_del(self._state[].poll_fd, self._fd)
        _release_entry(self._state, self._index)
        _ = self._state[].registrations[].fetch_sub(Int64(1))

    def op_id(self) -> Int64:
        """The op id of this registration: its kernel cookie."""
        return _op_id(self._generation, self._index)

    def fd(self) -> Int32:
        return self._fd

    def try_read(mut self, mut io: StepIo, buf: Span[UInt8, _]) -> IoAttempt:
        """Read into `buf` without blocking. IO_READY with the bytes read (0
        when the peer closed), IO_WOULD_BLOCK to park with (`park_read`),
        IO_ERROR with the errno, or IO_YIELD, without a call, when the
        step's budget is spent. A call that does not block spends one unit
        of the budget."""
        if not io._may_proceed():
            return IoAttempt(IO_YIELD, Int64(0), UInt16(0))
        var tick = self._tick()
        var r = try_io_read(self._fd, buf)
        return self._attempt(io, r.is_would_block(), r.is_error(), r.value(), tick)

    def try_write(mut self, mut io: StepIo, buf: Span[UInt8, _]) -> IoAttempt:
        """Write `buf` without blocking: as `try_read`, with the bytes
        written (perhaps fewer than `len(buf)`), and `park_write`."""
        if not io._may_proceed():
            return IoAttempt(IO_YIELD, Int64(0), UInt16(0))
        var tick = self._tick()
        var r = try_io_write(self._fd, buf)
        return self._attempt(io, r.is_would_block(), r.is_error(), r.value(), tick)

    def try_accept(mut self, mut io: StepIo) -> IoAttempt:
        """Accept a connection on this listening socket without blocking: as
        `try_read`, with the new descriptor, non-blocking, for the caller to
        own (`accepted_fd`), and `park_read` for the next connection."""
        if not io._may_proceed():
            return IoAttempt(IO_YIELD, Int64(0), UInt16(0))
        var tick = self._tick()
        var r = try_io_accept(self._fd)
        return self._attempt(io, r.is_would_block(), r.is_error(), r.value(), tick)

    def park_read(mut self, mut io: StepIo, attempt: IoAttempt) -> Bool:
        """Leave the running task in the read waiter field, after `attempt`,
        a `try_read` that would block. True when it is parked: the step
        returns PARKED, and the next readable edge wakes the task. False
        when an edge came since `attempt` (or `attempt` did not block): the
        step tries the read again."""
        if attempt._kind != IO_WOULD_BLOCK:
            return False
        ref entry = self._state[].entries.get_mut_interior(self._index)
        entry.read_waiter[].store(io._waiter)
        if self._clear_ready(READY_READ, attempt._tick):
            return True
        _clear_own_waiter(entry.read_waiter[], io._waiter)
        return False

    def park_write(mut self, mut io: StepIo, attempt: IoAttempt) -> Bool:
        """As `park_read`, for a `try_write` that would block and the write
        waiter field."""
        if attempt._kind != IO_WOULD_BLOCK:
            return False
        ref entry = self._state[].entries.get_mut_interior(self._index)
        entry.write_waiter[].store(io._waiter)
        if self._clear_ready(READY_WRITE, attempt._tick):
            return True
        _clear_own_waiter(entry.write_waiter[], io._waiter)
        return False

    def _attempt(
        self,
        mut io: StepIo,
        would_block: Bool,
        failed: Bool,
        value: Int64,
        tick: UInt16,
    ) -> IoAttempt:
        if would_block:
            return IoAttempt(IO_WOULD_BLOCK, Int64(0), tick)
        io._spend()
        if failed:
            return IoAttempt(IO_ERROR, value, tick)
        return IoAttempt(IO_READY, value, tick)

    def _clear_ready(mut self, bit: UInt64, tick: UInt16) -> Bool:
        """Clear the ready `bit` with one compare-and-swap if the tick is
        still `tick`; False, and no change, when it has moved."""
        ref entry = self._state[].entries.get_mut_interior(self._index)
        while True:
            var cur = entry.word[].load()
            if _tick(cur) != tick:
                return False
            var expected = cur
            if entry.word[].compare_exchange(
                expected, cur & ~(bit << _READY_SHIFT)
            ):
                return True

    def _tick(self) -> UInt16:
        """The readiness tick of the entry now."""
        return _tick(self._state[].entries.get_mut_interior(self._index).word[].load())


# -----------------------------------------------------------------------------
# A completion entry
# -----------------------------------------------------------------------------


struct _Completion(Movable):
    """One completion entry of the table, from `_take_completion` until it is
    dropped: the wait for a result that another thread writes
    (`_fill_begin`, `_fill_end`). Dropping it frees the entry, after any
    write that has begun."""

    var _state: ArcPointer[_ReactorState]
    var _index: Int
    var _generation: UInt64

    def __init__(
        out self,
        var state: ArcPointer[_ReactorState],
        index: Int,
        generation: UInt64,
    ):
        self._state = state^
        self._index = index
        self._generation = generation

    def __deinit__(deinit self):
        _release_entry(self._state, self._index)
        _ = self._state[].registrations[].fetch_sub(Int64(1))

    def op_id(self) -> Int64:
        """The op id of this entry."""
        return _op_id(self._generation, self._index)

    def index(self) -> Int:
        return self._index

    def generation(self) -> UInt64:
        return self._generation

    def is_ready(self) -> Bool:
        """Whether the result has been written (`_fill_end`)."""
        var word = self._state[].entries.get_mut_interior(self._index).word[].load()
        return (_readiness(word) & READY_READ) != UInt64(0)

    def park(mut self, waiter: UInt64) -> Bool:
        """Leave `waiter` in the read waiter field until the result comes.
        True when it is parked: the result is not written yet, and
        `_fill_end` takes the token. False when the result is there already:
        the token is cleared again, and the caller takes the result now. The
        token is stored before the ready bit is read, and `_fill_end` sets
        the bit before it takes the token, so one of the two always sees the
        other."""
        ref entry = self._state[].entries.get_mut_interior(self._index)
        entry.read_waiter[].store(waiter)
        if not self.is_ready():
            return True
        _clear_own_waiter(entry.read_waiter[], waiter)
        return False
