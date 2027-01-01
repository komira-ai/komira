"""The stub `async_rt.ops.waker_sink`: the `WakerSink` trait and `NoopSink`,
with the real ones' names, supertraits and fields (komira//src/async_rt/ops/
waker_sink.mojo)."""


trait WakerSink(Deinitable):
    """Sink for op-readiness notifications."""

    def wake(mut self, op_id: Int64) raises:
        ...


@fieldwise_init
struct NoopSink(WakerSink, Movable, Deinitable):
    """A sink that is never woken."""

    var _placeholder: UInt8

    def wake(mut self, op_id: Int64) raises:
        raise Error("NoopSink.wake should never be called")
