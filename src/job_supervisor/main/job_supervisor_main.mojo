# =============================================================================
# job_supervisor/main/job_supervisor_main.mojo: the job supervisor
# binary. Everything is `run_entrypoint` (entrypoint.mojo, whose header lists
# the flags and the exit status); this file picks the program's runtime, a
# `BlockingRuntime` (the supervisor's beats run one at a time on this
# thread), and hands `run_entrypoint` its reactor and the arguments. A
# runtime that cannot be built is a refused start (exit 2).
# =============================================================================

from std.sys import argv, exit

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime

from job_supervisor import run_entrypoint
from job_supervisor.entrypoint import EXIT_REFUSED


def main():
    var all = argv()
    var args = List[String]()
    for i in range(1, len(all)):
        args.append(String(all[i]))
    var status: Int
    try:
        var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        status = run_entrypoint[BlockingRuntime[NoopSink]](args, reactor)
    except e:
        print(String(e), file=FileDescriptor(2))
        status = EXIT_REFUSED
    exit(status)
