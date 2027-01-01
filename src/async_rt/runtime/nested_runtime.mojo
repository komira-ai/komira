# =============================================================================
# async_rt.runtime.nested_runtime — the "drives a runtime" mark and
# NestedRuntimeError
# =============================================================================
# A library never picks or starts a runtime
# (docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime"). `//:runtime_choice_lint` holds the rule where it can read it;
# this module holds it at run time, as tokio does: `Runtime::block_on` on a
# thread that already drives a runtime panics with "Cannot start a runtime
# from within a runtime".
#
# A thread that drives a runtime marks itself with
# `mark_thread_drives_runtime()`. The worker threads of
# `WorkStealingRuntime` (`_worker_entry`, work_stealing/worker.mojo) and of
# `PerCoreAsyncRuntime` (`_worker_pthread_entry`, runtime/pthread_worker.mojo)
# call it at their start, before they run a task. The thread that builds,
# starts, dispatches to and shuts down a runtime is not one of them and stays
# unmarked.
# `BlockingRuntime` (its construction and `block_on`) calls
# `refuse_nested_runtime(...)` first, which raises `NestedRuntimeError` on a
# marked thread. A private `BlockingRuntime` on
# such a thread would block it, and every task queued behind it, until its
# one call returns; the error names the mistake instead.
#
# The mark lives in the C shim (`reactor/_posix_shim.c`), in thread-local
# storage: a thread starts unmarked and keeps the mark until it ends.
# =============================================================================

from std.ffi import external_call


# What `NestedRuntimeError` says after its name and the call it refused.
comptime NESTED_RUNTIME_MESSAGE = "cannot start a runtime on a thread that drives one"


@fieldwise_init
struct NestedRuntimeError(Copyable, Movable, Writable):
    """A runtime was started, or driven with `block_on`, on a thread that
    already drives a runtime.

    `call` names what was refused: `BlockingRuntime` (its construction) or
    `block_on`. It writes
    `NestedRuntimeError: <call>: cannot start a runtime on a thread that
    drives one`.
    """

    var call: String

    def write_to(self, mut writer: Some[Writer]):
        writer.write("NestedRuntimeError: ", self.call, ": ", NESTED_RUNTIME_MESSAGE)


def mark_thread_drives_runtime():
    """Marks the calling thread as one that drives a runtime: from now until
    the thread ends, `refuse_nested_runtime` raises on it. Meant for a
    runtime's worker thread, once, at its start: `WorkStealingRuntime`'s
    workers call it."""
    # FFI-BOUNDARY: `komira_mark_thread_drives_runtime` is the C shim of this
    # module (reactor/_posix_shim.c); it takes no argument, returns nothing,
    # and writes only the calling thread's own thread-local mark. No pointer
    # crosses.
    external_call["komira_mark_thread_drives_runtime", NoneType]()


def thread_drives_runtime() -> Bool:
    """Whether the calling thread carries the mark
    `mark_thread_drives_runtime` sets."""
    # FFI-BOUNDARY: `komira_thread_drives_runtime` is the C shim of this
    # module; it takes no argument and returns the calling thread's mark as
    # an int32 (1 marked, 0 not). No pointer crosses.
    return external_call["komira_thread_drives_runtime", Int32]() != Int32(0)


def refuse_nested_runtime(call: String) raises NestedRuntimeError:
    """Raises `NestedRuntimeError` naming `call` when the calling thread
    drives a runtime; returns otherwise."""
    if thread_drives_runtime():
        raise NestedRuntimeError(call=call.copy())
