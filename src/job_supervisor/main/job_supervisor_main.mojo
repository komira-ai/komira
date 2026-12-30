# =============================================================================
# job_supervisor/main/job_supervisor_main.mojo: the job supervisor
# binary. Everything is `run_entrypoint` (entrypoint.mojo, whose header lists
# the flags and the exit status); this file only picks the runtime and hands
# it the arguments. The program is a synchronous caller, so its runtime is the
# blocking one.
# =============================================================================

from std.sys import argv, exit

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from job_supervisor import run_entrypoint


def main():
    var all = argv()
    var args = List[String]()
    for i in range(1, len(all)):
        args.append(String(all[i]))
    exit(run_entrypoint[BlockingRuntime[NoopSink]](args))
