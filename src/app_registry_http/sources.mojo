# =============================================================================
# app_registry_http/sources.mojo -- where the service takes the time and new
#   app ids from.
# =============================================================================
#
# The store reads no clock and draws no id (app_registry/store.mojo): the
# service gives both. `RegistryClock` is the time of a call, in microseconds
# since the epoch, and `AppIdSource` the id of a new app. The service runs on
# `SystemRegistryClock` and `UuidV7AppIds`; a test gives fixed ones, so every
# reply it reads is the same on every run.
# =============================================================================

from clock import now_unix_us
from db import Uuid, generate_uuidv7


trait RegistryClock(Deinitable, Movable):
    """The time of a call."""

    def now_us(mut self) -> Int64:
        """Microseconds since the epoch."""
        ...


trait AppIdSource(Deinitable, Movable):
    """The id of a new app: never one another app has."""

    def next_app_id(mut self) raises -> Uuid:
        """A new app id."""
        ...


struct SystemRegistryClock(RegistryClock):
    """The wall clock."""

    def __init__(out self):
        pass

    def now_us(mut self) -> Int64:
        return now_unix_us()


struct FixedRegistryClock(RegistryClock):
    """A clock a test sets."""

    var now: Int64

    def __init__(out self, now_us: Int64):
        self.now = now_us

    def now_us(mut self) -> Int64:
        return self.now


struct UuidV7AppIds(AppIdSource):
    """UUIDv7 ids: the wall clock's millisecond and 74 random bits, so two
    ids drawn in one millisecond differ."""

    def __init__(out self):
        pass

    def next_app_id(mut self) raises -> Uuid:
        return generate_uuidv7()
