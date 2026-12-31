# =============================================================================
# iceberg_write_runner -- the program behind the `:iceberg_write_komira` build
#   action. Everything is `run_iceberg_write_runner`
#   (iceberg_readback_tables.mojo, whose header describes the flag, the tables
#   and the files); this file only builds the program's runtime and hands it
#   the arguments and the runtime's reactor.
# =============================================================================

from std.sys import argv

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime

from iceberg_catalog.iceberg_readback_tables import run_iceberg_write_runner


def main() raises:
    var all = argv()
    var args = List[String]()
    for i in range(1, len(all)):
        args.append(String(all[i]))
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    run_iceberg_write_runner[BlockingRuntime[NoopSink]](reactor, args)
