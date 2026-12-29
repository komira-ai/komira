# =============================================================================
# runtime/named_thread.mojo -- a long-lived thread with a name, and its join
# =============================================================================
#
# `NamedThread[B]` starts one thread that runs `body.run()` once, under a
# name the system reports for it (`ps -L`, a debugger, `current_thread_name`).
# It is for a thread that lives as long as a service does, such as the worker
# that owns a lifecycle, not for a pool that grows: one handle is one thread,
# and nothing starts another. The blocking pool of the work-stealing runtime
# (work_stealing/blocking_pool.mojo) is a fixed set of them, each started
# once, when the runtime starts.
#
# START. The constructor returns once the thread runs under its name: it
# waits until the new thread has taken its reference to the shared cell and
# set its name. A name longer than `THREAD_NAME_MAX_BYTES` (15, Linux's limit
# without the closing NUL) is refused before any thread starts, never cut.
# The thread's stack is 8 MiB on every platform, as a runtime worker's
# (runtime/pthread_worker.mojo).
#
# JOIN. `join` waits for `run` to return and hands the body back as `run`
# left it, or raises what `run` raised, naming the thread. A handle dropped
# without `join` detaches the thread: it runs on to its end, and the cell it
# shares with the handle is freed by whichever of the two lets go last. So a
# thread that never returns (a call stuck in the kernel) never keeps its
# owner from ending.
#
# FFI-BOUNDARY: this file calls the C shim's `komira_pthread_create_sized`
# (reactor/_posix_shim.c) and libc's `pthread_self`, `pthread_setname_np`,
# `pthread_getname_np` and `pthread_detach`; `pthread_join` is called through
# `join_worker_pthread` (runtime/pthread_worker.mojo, the one binding of that
# symbol in this package). The one pointer handed to a new thread is the
# address of the `_Handoff` on the stack of `NamedThread.__init__`, which does
# not return before the thread has said it is done with it; the thread owns
# nothing through that pointer and frees nothing. Every other pointer passed
# to libc is to a local the call outlives, and libc keeps none of them.
# =============================================================================

from std.ffi import external_call
from std.memory import ArcPointer, UnsafePointer
from std.sys.info import CompilationTarget

from clock import MonotonicClock
from sync import Condvar

from async_rt.runtime.pthread_worker import join_worker_pthread


comptime THREAD_NAME_MAX_BYTES = 15
"""The longest name a thread may carry, in bytes: Linux keeps 16 with the
closing NUL."""

# The stack of the thread: 8 MiB on every platform, as a runtime worker's;
# without a stated size macOS gives 512 KiB. Address space only: the pages a
# thread never touches are never resident.
comptime _THREAD_STACK_BYTES: Int = 8 * 1024 * 1024

# Canonical FFI origin (FFI-BOUNDARY: pthread): a concrete, immutable static
# origin. The `void *` argument and result of a thread's entry are opaque and
# cross the ABI by value.
comptime _FFI_ORIGIN = ImmStaticOrigin
# SAFETY: `_FfiHandle` carries exactly one address in this file: that of the
# `_Handoff` on the stack of `NamedThread.__init__` (or NULL, `_ffi_null`).
# `ImmStaticOrigin` is the concrete origin the C ABI's `void *` crosses under;
# it does not make the handoff live for the program's life. What bounds every
# access is the start handshake: `__init__` does not return, and so does not
# free its stack frame, before the new thread has given `_Handoff.started`,
# and the thread reads and writes the handoff only up to giving it
# (`_thread_entry`). Neither side keeps the address after that.
comptime _FfiHandle = UnsafePointer[NoneType, _FFI_ORIGIN]


trait ThreadBody(Movable, Deinitable):
    """What a `NamedThread` runs: `run` is called once, on the new thread.
    What it raises, `join` raises."""

    def run(mut self) raises:
        ...


struct _ThreadCell[B: ThreadBody](Movable):
    """What the thread and its handle share: the body, the name, and what
    became of `run`. The thread writes `failed` and `error` before it ends;
    the handle reads them only after `pthread_join` returned."""

    var body: Optional[Self.B]
    var name: String
    var failed: Bool
    var error: String

    def __init__(out self, name: String, var body: Self.B):
        self.body = Optional[Self.B](body^)
        self.name = name.copy()
        self.failed = False
        self.error = String()


struct _Handoff[B: ThreadBody]:
    """Lives on the stack of `NamedThread.__init__` while the thread starts:
    the thread takes `cell` out of it, names itself, gives `started`, and
    does not touch it again. Only that thread gives `started`, so a wait on
    it that returns True has seen all of that."""

    var cell: Optional[ArcPointer[_ThreadCell[Self.B]]]
    var started: Condvar

    def __init__(out self, cell: ArcPointer[_ThreadCell[Self.B]]):
        self.cell = Optional(ArcPointer[_ThreadCell[Self.B]](copy=cell))
        self.started = Condvar()


@always_inline
def _ffi_null() -> _FfiHandle:
    """A NULL opaque handle (the standard library has no null pointer
    constructor).

    # SAFETY: `Optional[UnsafePointer[...]]` is layout-compatible with the
    # bare pointer; `None` is the all-zero NULL bit pattern.
    """
    var none: Optional[_FfiHandle] = None
    return UnsafePointer(to=none).bitcast[_FfiHandle]()[]


def _thread_self() -> UInt64:
    """`pthread_self()`: the calling thread's handle (an `unsigned long` on
    Linux, an opaque pointer on macOS)."""
    return external_call["pthread_self", UInt64]()


def _name_this_thread(name: String):
    """Gives the calling thread `name`, at most `THREAD_NAME_MAX_BYTES`
    long (checked by the caller). A failure leaves the thread unnamed."""
    var c_name = name.copy()
    # SAFETY: `c_name` is a local the call outlives; `as_c_string_slice`
    # ends it with a NUL, and libc copies the name before it returns.
    comptime if CompilationTarget.is_macos():
        # macOS names only the calling thread.
        _ = external_call["pthread_setname_np", Int32](
            c_name.as_c_string_slice().unsafe_ptr()
        )
    else:
        _ = external_call["pthread_setname_np", Int32](
            _thread_self(), c_name.as_c_string_slice().unsafe_ptr()
        )


def current_thread_name() -> String:
    """The name the system reports for the calling thread: the one a
    `NamedThread` gave it, or the platform's default (the program's name on
    Linux's main thread, empty on macOS's). Empty when it cannot be read."""
    var buf = List[UInt8](length=THREAD_NAME_MAX_BYTES + 1, fill=UInt8(0))
    # SAFETY: `buf` is a local of `THREAD_NAME_MAX_BYTES + 1` bytes, the
    # length passed; libc writes at most that many, NUL included, and keeps
    # no pointer to it.
    var rc = external_call["pthread_getname_np", Int32](
        _thread_self(), buf.unsafe_ptr(), len(buf)
    )
    if rc != Int32(0):
        return String()
    var named = List[UInt8](capacity=len(buf))
    for i in range(len(buf)):
        if buf[i] == UInt8(0):
            break
        named.append(buf[i])
    return String(unsafe_from_utf8=Span(named))


def _thread_entry[B: ThreadBody](arg: _FfiHandle) -> _FfiHandle:
    """The thread's start routine: takes its reference to the cell, names
    the thread, says so, then runs the body once.

    # SAFETY: FFI-BOUNDARY. `arg` is the address of the `_Handoff` on the
    # stack of `NamedThread.__init__`, which waits until `started` is given
    # before it returns; this thread reads and writes the handoff only up to
    # giving it, and never after.
    """
    var handoff = arg.bitcast[_Handoff[B]]().unsafe_mut_cast[True]()
    var cell = handoff[].cell.take()
    _name_this_thread(cell[].name)
    handoff[].started.notify()

    var body = cell[].body.take()
    var failed = False
    var failure = String()
    try:
        body.run()
    except e:
        failed = True
        failure = String(e)
    cell[].body = Optional[B](body^)
    if failed:
        cell[].error = failure^
        cell[].failed = True
    return _ffi_null()


struct NamedThread[B: ThreadBody](Movable, Deinitable):
    """One long-lived thread, under a name, running `B.run` once.

    Made with a name and a body, it starts the thread and returns once the
    thread runs under that name. `join` waits for `run` to return and hands
    the body back; a handle dropped without `join` lets the thread run on to
    its end (detached).
    """

    var _cell: ArcPointer[_ThreadCell[Self.B]]
    var _tid: UInt64
    var _joined: Bool

    def __init__(out self, name: String, var body: Self.B) raises:
        """Starts the thread. Raises, naming the thread, when `name` is
        longer than `THREAD_NAME_MAX_BYTES` (no thread starts) or the thread
        cannot be started."""
        if name.byte_length() > THREAD_NAME_MAX_BYTES:
            raise Error(
                "NamedThread "
                + name
                + ": a thread name is at most "
                + String(THREAD_NAME_MAX_BYTES)
                + " bytes, got "
                + String(name.byte_length())
            )
        var cell = ArcPointer(_ThreadCell[Self.B](name, body^))
        var handoff = _Handoff[Self.B](cell)
        var tid = UInt64(0)
        # SAFETY: `tid` and `handoff` are locals of this call. pthread_create
        # writes the thread's handle to `tid` and keeps no pointer to it. The
        # thread reaches `handoff` through `arg` only until it gives
        # `started`, and this call does not return before it has taken that.
        var arg = (
            UnsafePointer(to=handoff)
            .bitcast[NoneType]()
            .unsafe_mut_cast[False]()
            .unsafe_origin_cast[_FFI_ORIGIN]()
        )
        var rc = external_call["komira_pthread_create_sized", Int32](
            UnsafePointer(to=tid).bitcast[UInt8](),
            _thread_entry[Self.B],
            arg,
            _THREAD_STACK_BYTES,
        )
        if rc != Int32(0):
            raise Error(
                "NamedThread "
                + name
                + ": the thread could not be started (error "
                + String(rc)
                + ")"
            )
        # True only once the thread gave `started`: the monotonic clock never
        # reads the limit.
        _ = handoff.started.wait_until(MonotonicClock(), UInt64.MAX)
        self._cell = cell^
        self._tid = tid
        self._joined = False

    def __del__(deinit self):
        """A thread not joined is detached: it runs on to its end and frees
        what is left of it then."""
        if not self._joined:
            _ = external_call["pthread_detach", Int32](self._tid)

    def name(self) -> String:
        """The name the thread runs under."""
        return self._cell[].name.copy()

    def join(mut self) raises -> Self.B:
        """Waits for `run` to return and hands the body back as `run` left
        it. Raises what `run` raised, and when the thread was joined
        before, each naming the thread."""
        if self._joined:
            raise Error("NamedThread " + self.name() + ": already joined")
        self._joined = True
        var rc = join_worker_pthread(Int64(self._tid))
        if rc != Int32(0):
            raise Error(
                "NamedThread "
                + self.name()
                + ": pthread_join failed (error "
                + String(rc)
                + ")"
            )
        if self._cell[].failed:
            raise Error("NamedThread " + self.name() + ": " + self._cell[].error)
        return self._cell[].body.take()
