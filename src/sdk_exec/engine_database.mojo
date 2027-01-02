# =============================================================================
# engine_database — the runtime a plan's database I/O runs on.
# =============================================================================
#
# docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime": a scan kind that reaches a database server
# (`ScanMorselResolver.learn_binding` and `open_scan`) and a database sink
# take the reactor their caller drives and start no runtime of their own. The
# engine is their caller. It runs a plan synchronously on the thread that
# called it, so it drives a reactor of the current-thread runtime there.
#
#   EngineDatabaseRuntime     that runtime's type. A kind generic over
#                             `[RT: Runtime]` (the Postgres kinds and sink) is
#                             instantiated with it where it is registered or
#                             made, so the engine, an entry point, is the one
#                             place that picks it.
#   engine_database_reactor() a reactor of that runtime for the calling
#                             thread: `run_plan_batch` builds one for a plan
#                             that reads a scan of a registered kind, and the
#                             caller that makes a database sink builds one for
#                             the sink to own. A thread that already drives a
#                             runtime (a worker of `WorkStealingRuntime` or
#                             of `PerCoreAsyncRuntime`) is
#                             refused with `NestedRuntimeError`, as building a
#                             `BlockingRuntime` there is.
# =============================================================================

from std.sys.info import CompilationTarget

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.nested_runtime import refuse_nested_runtime


comptime EngineDatabaseRuntime = BlockingRuntime[NoopSink]
"""The runtime whose reactor drives a plan's database I/O: the current-thread
runtime, on the thread that runs the plan."""


def engine_database_reactor() raises -> Reactor[NoopSink]:
    """A reactor of `EngineDatabaseRuntime` for the calling thread, which drives
    it: epoll on Linux, kqueue on macOS, as `BlockingRuntime.new` picks.

    Raises:
        `NestedRuntimeError: engine_database_reactor: cannot start a runtime
        on a thread that drives one`, as an `Error` with that text, on a
        thread that drives a runtime; nothing is built.
        The reactor's own refusal when the system gives no descriptor.
    """
    try:
        refuse_nested_runtime(String("engine_database_reactor"))
    except e:
        raise Error(String(e))
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
