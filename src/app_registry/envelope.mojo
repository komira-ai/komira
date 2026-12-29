# =============================================================================
# app_registry/envelope.mojo -- the key of an app, who changed it, and one
#   stored version of its record.
# =============================================================================
#
# An app is found by its `AppKey`, `(environment_id, name)`: a name is unique
# in its environment and never reused. Each change makes a new `Envelope`, the
# version envelope of docs/design/app_integration_framework.md ("The v1
# wire") without its `health`, which is not stored with the record: the app's
# id (the same in every version), the version from 1 up, whether the app is
# retired, who made the change, when (microseconds since the epoch, given by
# the caller: a store reads no clock) and the record as stored at that
# version. A stored version is never edited.
# =============================================================================

from app_record import AppRecord
from db import Uuid

# The `state` of an envelope on the wire.
comptime STATE_ACTIVE: StaticString = "active"
comptime STATE_RETIRED: StaticString = "retired"

# The kinds of `changed_by`: a person by id, or an app by name (`registry` for
# the version the registry writes for itself at its first start).
comptime CHANGED_BY_APP: StaticString = "app"
comptime CHANGED_BY_PERSON: StaticString = "person"


@fieldwise_init
struct AppKey(Copyable, Equatable, Movable, Writable):
    """The key of an app: its environment and its name."""

    var environment_id: String
    var name: String

    @staticmethod
    def of(record: AppRecord) -> AppKey:
        """The key the record is stored under."""
        return AppKey(environment_id=record.environment_id.copy(), name=record.name.copy())

    def __eq__(self, other: Self) -> Bool:
        return self.environment_id == other.environment_id and self.name == other.name

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.environment_id, "/", self.name)


@fieldwise_init
struct ChangedBy(Copyable, Equatable, Movable):
    """Who made a version: `kind` CHANGED_BY_PERSON with the person's id, or
    CHANGED_BY_APP with the app's name. The JSON form is `{kind: id}`."""

    var kind: String
    var id: String

    @staticmethod
    def person(var id: String) -> ChangedBy:
        return ChangedBy(kind=String(CHANGED_BY_PERSON), id=id^)

    @staticmethod
    def app(var name: String) -> ChangedBy:
        return ChangedBy(kind=String(CHANGED_BY_APP), id=name^)

    def __eq__(self, other: Self) -> Bool:
        return self.kind == other.kind and self.id == other.id


@fieldwise_init
struct Envelope(Copyable, Equatable, Movable):
    """One stored version of an app's record (see the module header)."""

    var app_id: Uuid
    var version: Int64
    var retired: Bool
    var changed_by: ChangedBy
    var changed_at_us: Int64
    var record: AppRecord

    def key(self) -> AppKey:
        return AppKey.of(self.record)

    def state(self) -> StaticString:
        """STATE_RETIRED or STATE_ACTIVE."""
        if self.retired:
            return STATE_RETIRED
        return STATE_ACTIVE

    def __eq__(self, other: Self) -> Bool:
        return (
            self.app_id == other.app_id
            and self.version == other.version
            and self.retired == other.retired
            and self.changed_by == other.changed_by
            and self.changed_at_us == other.changed_at_us
            and self.record == other.record
        )


@fieldwise_init
struct WriteResult(Copyable, Movable):
    """What a Register or an Update gives: the current envelope after the
    call, and whether the call stored it (`wrote`) or found it already
    there (a repeat after a lost reply)."""

    var envelope: Envelope
    var wrote: Bool


@fieldwise_init
struct RetireResult(Copyable, Movable):
    """What a Retire gives: the retired envelope; whether this call stored it
    (`retired_now`, False for a repeat); and, when this call retired the app
    and could not pass the retirement on to the ports, the cause
    (`pass_on_failure`). The app is retired either way; `pass_on_retired`
    tries again."""

    var envelope: Envelope
    var retired_now: Bool
    var pass_on_failure: Optional[String]


@fieldwise_init
struct AppPage(Copyable, Movable):
    """One page of List: the current envelopes in name order, and the last
    name of the page when another page follows (`next_after`)."""

    var apps: List[Envelope]
    var next_after: Optional[String]


@fieldwise_init
struct VersionPage(Copyable, Movable):
    """One page of History: an app's envelopes oldest first, and the last
    version of the page when another page follows (`next_after`)."""

    var versions: List[Envelope]
    var next_after: Optional[Int64]
