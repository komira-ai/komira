# =============================================================================
# async_rt.reactor.per_core_reactor — the per-core Reactor behind a handle
# =============================================================================
# Code generic over `ReactorHandle` (reactor_handle.mojo) that needs more of
# the per-core `Reactor` than the handle's calls reaches it here. Such code
# runs on the per-core runtime only: a handle that is not a `Reactor` (a
# work-stealing `TaskReactor`) fails to compile, with the message below.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.reactor.reactor_handle import ReactorHandle


def per_core_reactor[
    R: ReactorHandle
](ref reactor: R) -> ref [reactor] Reactor[R.Sink]:
    """The per-core `Reactor` behind `reactor`, for code generic over
    `ReactorHandle` that needs more of the reactor than the handle's calls
    (`alloc_op_id`, `submit`, `is_ready`). Such code runs on the per-core
    runtime only: a handle that is not a `Reactor` (a work-stealing
    `TaskReactor`) fails to compile here, with the message below."""
    comptime assert (R == Reactor[R.Sink]), (
        "per_core_reactor: this code runs on the per-core Reactor only; a"
        " work-stealing TaskReactor offers only the ReactorHandle calls"
    )
    return rebind[Reactor[R.Sink]](reactor)
