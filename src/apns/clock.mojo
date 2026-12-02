# =============================================================================
# apns/clock.mojo -- the wall clock an APNs provider reads.
# =============================================================================
#
# A provider token's `iat` and a wake's `apns-expiration` are Unix seconds,
# so the provider reads the wall clock (CLOCK_REALTIME), not a monotonic
# one. The same reading decides when the provider signs a new token
# (provider.mojo), so one injected clock drives every time decision the
# provider makes and a test can move it.
#
# `SystemApnsClock` reads `clock.now_unix_ms`. A test passes its own
# conformer.
# =============================================================================

from clock import now_unix_ms


trait ApnsClock(Movable, Deinitable):
    """A source of the current time in whole Unix seconds."""

    def now_unix_seconds(mut self) -> Int64:
        ...


struct SystemApnsClock(ApnsClock, Movable, Deinitable):
    """The process wall clock (`CLOCK_REALTIME`), in whole seconds."""

    def __init__(out self):
        pass

    def now_unix_seconds(mut self) -> Int64:
        return now_unix_ms() // Int64(1000)
