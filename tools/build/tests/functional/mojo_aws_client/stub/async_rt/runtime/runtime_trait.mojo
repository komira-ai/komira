"""The stub `async_rt.runtime.runtime_trait`: the `Runtime` trait with its
associated `Sink`, the one member generic code outside async_rt uses, to
name the `Reactor[RT.Sink]` its caller passes in (the real trait,
komira//src/async_rt/runtime/runtime_trait.mojo, has more)."""

from async_rt.ops.waker_sink import WakerSink


trait Runtime(Movable, Deinitable):
    """A runtime, as far as `Reactor[RT.Sink]` needs it."""

    comptime Sink: WakerSink & Movable & Deinitable
