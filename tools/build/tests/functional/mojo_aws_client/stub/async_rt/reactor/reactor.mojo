"""The stub `async_rt.reactor.reactor`: `Reactor[S]`, which owns its sink
and does nothing else (the real one, komira//src/async_rt/reactor/
reactor.mojo, is the I/O multiplexer)."""

from async_rt.ops.waker_sink import WakerSink


struct Reactor[S: WakerSink & Movable & Deinitable](Movable, Deinitable):
    var sink: Self.S

    def __init__(out self, var sink: Self.S):
        self.sink = sink^
