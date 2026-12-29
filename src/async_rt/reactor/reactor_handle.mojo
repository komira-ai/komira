# =============================================================================
# async_rt.reactor.reactor_handle — the reactor calls a suspendable handler
# makes
# =============================================================================
# docs/design/work_stealing_runtime.md, "Thread safety in Mojo": a
# `SuspendableHandler` (runtime/suspendable_handler.mojo) is handed its
# reactor on each `step`, and holds no borrow of it between steps. On the
# per-core runtime that reactor is the worker's own `Reactor`, which one
# thread drives. On the work-stealing runtime two workers must not hold `mut`
# on one reactor, so a handler task is handed a `TaskReactor`
# (work_stealing/handler_task.mojo) instead: the shared reactor, and the
# registrations and timers the handler made through it.
#
# `ReactorHandle` is what the two have in common: register a descriptor for
# reading, set a timer, and deregister either by the op id they hand back. A
# handler parks by returning PARKED with one of those op ids; the runtime
# wakes it when the descriptor is readable or the timer fires.
#
# Code that needs more of the per-core `Reactor` than this (it allocates op
# ids of its own, or submits work) reaches the `Reactor` itself with
# `per_core_reactor` (per_core_reactor.mojo), which refuses, at compile time
# and by name, a handle that is not one.
# =============================================================================

from async_rt.ops.waker_sink import WakerSink


trait ReactorHandle:
    """A reactor a suspendable handler registers its waits with: the
    per-core `Reactor`, or a work-stealing handler task's `TaskReactor`."""

    # The sink of the runtime the reactor belongs to, as `Runtime.Sink`: the
    # per-core `Reactor[S]`'s `S`, and `NoopSink` on the work-stealing
    # runtime, whose `Sink` it is.
    comptime Sink: WakerSink & Movable & Deinitable

    def register_read(mut self, fd: Int32) raises -> Int64:
        """Register `fd`, a socket or a pipe the caller owns, for read
        readiness, and return the op id to park on. Deregister it before
        closing `fd`. Raises when the reactor refuses `fd`, or has no room
        for another registration."""
        ...

    def register_timer(mut self, deadline_ns: Int64) raises -> Int64:
        """Set a timer that fires once, `deadline_ns` nanoseconds from now
        (at once when it is not positive), and return the op id to park on.
        Raises when the reactor has no room for another timer."""
        ...

    def deregister(mut self, op_id: Int64) raises:
        """Remove the registration or timer of `op_id`: a handler parked on
        it is not woken by it after this. An op id the reactor does not hold
        (deregistered already, or never registered) is left alone."""
        ...
