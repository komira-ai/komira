"""The stub `async_rt.runtime.blocking_runtime`: `BlockingRuntime[S]`, which
owns one `Reactor[S]` and hands out a mutable reference to it (the real
one, komira//src/async_rt/runtime/blocking_runtime.mojo, also drives it)."""

from async_rt.ops.waker_sink import WakerSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime


struct BlockingRuntime[
    S: WakerSink & Movable & Deinitable,
](Runtime, Movable, Deinitable):
    comptime Sink = Self.S

    var _reactor: Reactor[Self.S]

    def __init__(out self, var sink: Self.S) raises:
        self._reactor = Reactor[Self.S](sink^)

    @staticmethod
    def new(var sink: Self.S) raises -> BlockingRuntime[Self.S]:
        return BlockingRuntime[Self.S](sink^)

    def reactor(mut self) -> ref [self._reactor] Reactor[Self.S]:
        return self._reactor
