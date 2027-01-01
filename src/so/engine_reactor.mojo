"""The reactor of the engine runtime that libkomira's calls hand to a library.

libkomira is the program here: it picks the engine's runtime (`EngineRuntime`)
and builds each reactor of that runtime's sink on the host's own backend
(kqueue on macOS, epoll elsewhere). `gcs_access` builds its GCS client with
one, `store_fs` hands `engine_reactor` to each Azure client and each S3 file
system as its reactor factory, and the session passes one to its in-memory
secret store with each resolve (`bindings`, `session_logins`), which leaves it
untouched. Building a reactor starts no runtime and dials nothing.
"""

from std.sys.info import CompilationTarget

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from sdk_exec.engine_context import EngineRuntime


def engine_reactor() raises -> Reactor[EngineRuntime.Sink]:
    """A reactor of the engine runtime's sink, on the host's own backend."""
    var backend = BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    return Reactor[EngineRuntime.Sink](NoopSink(_placeholder=UInt8(0)), backend)
