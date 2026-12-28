# =============================================================================
# app_registry/rules.mojo -- what a write does, given the current version.
# =============================================================================
#
# Both stores run the same decisions, so they cannot disagree. A decision
# reads the app's current envelope (None for an unknown key) and the call,
# and answers one of:
#
#   WRITE   store the next version (1 for a new app, else current + 1);
#   KEEP    store nothing and answer the current envelope;
#   REFUSE  raise `refusal`.
#
# Register (docs/design/app_integration_framework.md, "Register"): an unknown
# key is written as version 1; a retired name is name_retired; an active one
# whose current record equals the submitted record is kept (a repeat after a
# lost reply); any other is name_taken.
#
# Update ("The base_version rule"), in the order of "Validation order", step
# 12: app_not_found; app_retired (before the base_version rule, so a retried
# Update after a Retire is refused); immutable_field when organization_id
# changes; then base_version: above the current version is invalid_value;
# an equal record is kept whatever older or equal base it names; at the
# current version a different record is written as n + 1; older with a
# different record is version_conflict with the current version.
#
# Retire ("Retire"): app_not_found; a retired app is kept (a repeat adds no
# version); an active one is written as n + 1 with the record unchanged.
# =============================================================================

from app_record import AppRecord, check_record
from db import Uuid

from app_registry.envelope import ChangedBy, Envelope
from app_registry.errors import (
    APP_NOT_FOUND,
    APP_RETIRED,
    IMMUTABLE_FIELD,
    INVALID_CURSOR,
    INVALID_PARAM,
    INVALID_VALUE,
    NAME_RETIRED,
    NAME_TAKEN,
    RegistryError,
    VERSION_CONFLICT,
)

comptime WRITE: Int = 0
comptime KEEP: Int = 1
comptime REFUSE: Int = 2

# The page size of List and History: 1 to PAGE_MAX_LIMIT.
comptime PAGE_MAX_LIMIT: Int = 200


@fieldwise_init
struct Decision(Copyable, Movable):
    """WRITE, KEEP, or REFUSE with its `refusal`."""

    var kind: Int
    var refusal: Optional[RegistryError]

    @staticmethod
    def write() -> Decision:
        return Decision(kind=WRITE, refusal=None)

    @staticmethod
    def keep() -> Decision:
        return Decision(kind=KEEP, refusal=None)

    @staticmethod
    def refuse(var refusal: RegistryError) -> Decision:
        return Decision(kind=REFUSE, refusal=refusal^)


def not_found() -> RegistryError:
    return RegistryError(APP_NOT_FOUND, String("no app has the name in this environment"))


def decide_register(current: Optional[Envelope], record: AppRecord) -> Decision:
    """Register of `record` over the app's `current` envelope."""
    if not current:
        return Decision.write()
    if current.value().retired:
        return Decision.refuse(RegistryError(NAME_RETIRED, String("the name belongs to a retired app")))
    if current.value().record == record:
        return Decision.keep()
    return Decision.refuse(RegistryError(NAME_TAKEN, String("the name belongs to an app with another record")))


def decide_update(current: Optional[Envelope], base_version: Int64, record: AppRecord) -> Decision:
    """Update to `record` from `base_version`."""
    if not current:
        return Decision.refuse(not_found())
    ref cur = current.value()
    if cur.retired:
        return Decision.refuse(RegistryError(APP_RETIRED, String("the app is retired")))
    if record.organization_id != cur.record.organization_id:
        return Decision.refuse(
            RegistryError(
                IMMUTABLE_FIELD,
                String("an update cannot change the organization"),
                field=String("/record/organization_id"),
            )
        )
    if base_version > cur.version:
        return Decision.refuse(
            RegistryError(
                INVALID_VALUE,
                String("base_version is above the current version"),
                field=String("/base_version"),
            )
        )
    if record == cur.record:
        return Decision.keep()
    if base_version == cur.version:
        return Decision.write()
    return Decision.refuse(
        RegistryError(
            VERSION_CONFLICT,
            String("the record changed since version ")
            + String(base_version)
            + "; read version "
            + String(cur.version)
            + " and send the change again",
            current_version=Optional[Int64](cur.version),
        )
    )


def decide_retire(current: Optional[Envelope]) -> Decision:
    """Retire of the app whose current envelope is `current`."""
    if not current:
        return Decision.refuse(not_found())
    if current.value().retired:
        return Decision.keep()
    return Decision.write()


def next_envelope(
    current: Optional[Envelope],
    app_id: Uuid,
    retired: Bool,
    changed_by: ChangedBy,
    changed_at_us: Int64,
    var record: AppRecord,
) -> Envelope:
    """The version a WRITE stores: version 1 under `app_id` for a new app,
    else the current version + 1 under the current app id."""
    if current:
        return Envelope(
            app_id=current.value().app_id,
            version=current.value().version + 1,
            retired=retired,
            changed_by=changed_by.copy(),
            changed_at_us=changed_at_us,
            record=record^,
        )
    return Envelope(
        app_id=app_id,
        version=1,
        retired=retired,
        changed_by=changed_by.copy(),
        changed_at_us=changed_at_us,
        record=record^,
    )


def check_base_version(base_version: Int64) raises RegistryError:
    """An Update's base_version is an integer of at least 1."""
    if base_version < 1:
        raise RegistryError(INVALID_VALUE, String("base_version is under 1"), field=String("/base_version"))


def check_limit(limit: Int) raises RegistryError:
    """A page holds 1 to PAGE_MAX_LIMIT items."""
    if limit < 1 or limit > PAGE_MAX_LIMIT:
        raise RegistryError(INVALID_PARAM, String("limit is outside 1 to 200"), param=String("limit"))


def check_version(version: Optional[Int64]) raises RegistryError:
    """A version asked for is at least 1."""
    if version and version.value() < 1:
        raise RegistryError(INVALID_PARAM, String("version is under 1"), param=String("version"))


def check_after_version(after_version: Int64) raises RegistryError:
    """A History cursor is a version already read, or 0 for the first page."""
    if after_version < 0:
        raise RegistryError(INVALID_CURSOR, String("the cursor is under 0"), param=String("cursor"))


def checked(record: AppRecord, prefix: StaticString) raises RegistryError:
    """`check_record`, its refusal as a RegistryError with the pointer under
    `prefix`."""
    try:
        check_record(record)
    except e:
        raise RegistryError.from_record(e, prefix)
