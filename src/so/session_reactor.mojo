"""The reactor a session passes to its secret store.

`SessionSecretStore` answers from memory and leaves the reactor it is given
untouched, so the reactor is only the argument `SecretStore.resolve` takes. It
is the engine runtime's (`sdk_exec`'s `EngineRuntime`), built on the host's own
backend as `gcs_access.mojo` builds the reactor of its GCS client. Building it
starts no runtime and dials nothing.
"""

from std.sys.info import CompilationTarget

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from sdk_exec.engine_context import EngineRuntime


def session_reactor() raises -> Reactor[EngineRuntime.Sink]:
    """A reactor of the engine runtime's sink, on the host's own backend."""
    var backend = BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    return Reactor[EngineRuntime.Sink](NoopSink(_placeholder=UInt8(0)), backend)
