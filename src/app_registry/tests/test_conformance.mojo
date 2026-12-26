# =============================================================================
# test_conformance.mojo -- the RegistryStore contract, run on both stores.
# =============================================================================
#
# Each check below is one generic body over `S: RegistryStore`, run on a new
# `MemoryRegistryStore` and on a new `DbRegistryStore` over an in-memory
# SQLite database with the migration chain applied. Postgres runs the same
# store code (`DbRegistryStore[PgDatabase]`); no build action has a Postgres
# server, so SQLite stands in for it here. Ids and times are fixed: nothing
# reads a clock.
#
#   test_register_stores_version_1
#       a new app is version 1, active, under the given app id, changed by
#       and at what the caller gave; get answers the same envelope
#   test_register_repeat_keeps_version_1
#       the same record again stores nothing and answers the first envelope
#   test_register_refusals
#       another record under an active name is name_taken, any record under a
#       retired name is name_retired, an app id another app has is internal;
#       none of them stores a version
#   test_key_is_environment_and_name
#       one name in two environments is two apps with their own histories
#   test_register_checks_the_record
#       a record check_record refuses is refused with its code and pointer,
#       and nothing is stored
#   test_update_at_current_version_appends
#       an Update at the current version with another record stores n + 1;
#       version 1 still reads back exactly as it was stored
#   test_update_keeps_an_equal_record
#       an equal record at the current or an older base_version stores nothing
#       and answers the current envelope
#   test_update_older_base_conflicts
#       an older base_version with another record is version_conflict naming
#       the current version, and stores nothing; two writers that read the
#       same version: the second is refused
#   test_update_refusals_in_order
#       base_version under 1 (before the record's own checks), a record
#       check_record refuses (pointer under /record), app_not_found,
#       app_retired (before the base_version rule), immutable_field (before
#       the base_version rule), base_version above the current version
#   test_retire_appends_and_passes_on
#       Retire stores n + 1, retired, with the record unchanged; the issuer
#       and then the notification port are called once with the app's id and
#       key; every earlier version still reads back
#   test_retire_repeat_and_unknown
#       a repeat Retire stores nothing and calls no port; Retire of an
#       unknown app is app_not_found and calls no port
#   test_retire_with_failing_ports
#       a failing issuer or notification port leaves the app retired, names
#       the failure, and leaves the retirement to pass_on_retired, which
#       retries in key order until each port took the call once; a repeat
#       Retire of a waiting app calls no port and leaves it waiting
#   test_get_refusals
#       an unknown app, a version the app does not have, a version under 1
#   test_list_order_filter_and_pages
#       bytewise name order within one environment, retired apps only on
#       request, pages by limit and after_name with next_after on every page
#       but the last, the limit's bounds
#   test_versions_pages
#       oldest first, pages by after_version, an empty page past the end, the
#       limit's and cursor's bounds, an unknown app
#   test_values_write_themselves
#       the error and key texts, the state names, changed_by by an app
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from app_record import AppRecord, parse_record
from db import Uuid, from_hyphenated
from db_sqlite import SqliteDatabase

from app_registry import (
    APP_NOT_FOUND,
    APP_RETIRED,
    AppKey,
    CHANGED_BY_APP,
    ChangedBy,
    DbRegistryStore,
    Envelope,
    IMMUTABLE_FIELD,
    INTERNAL,
    INVALID_CURSOR,
    INVALID_PARAM,
    INVALID_VALUE,
    IssuerPort,
    MemoryRegistryStore,
    NAME_RETIRED,
    NAME_TAKEN,
    NotificationPort,
    PAGE_MAX_LIMIT,
    RegistryError,
    RegistryStore,
    STATE_ACTIVE,
    STATE_RETIRED,
    VERSION_CONFLICT,
    VERSION_NOT_FOUND,
    migrate,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime Sql = DbRegistryStore[SqliteDatabase]
comptime ORG = "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"
comptime OTHER_ORG = "0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"
comptime PERSON = "0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"
comptime T0: Int64 = 1790000000000000
comptime T1: Int64 = 1790000060000000
comptime T2: Int64 = 1790000120000000
comptime T3: Int64 = 1790000180000000


# ---- fixtures ----


struct FakeIssuer(IssuerPort):
    """Records each call as `issuer <environment>/<name> <app id>`; raises
    `issuer down` while `fail`."""

    var calls: List[String]
    var fail: Bool

    def __init__(out self, fail: Bool = False):
        self.calls = List[String]()
        self.fail = fail

    def disable_app(mut self, app_id: Uuid, key: AppKey) raises:
        if self.fail:
            raise Error("issuer down")
        self.calls.append(String("issuer ") + String(key) + " " + String(app_id))


struct FakeNotifier(NotificationPort):
    """Records each call as `notify <environment>/<name> <app id>`; raises
    `notifications down` while `fail`."""

    var calls: List[String]
    var fail: Bool

    def __init__(out self, fail: Bool = False):
        self.calls = List[String]()
        self.fail = fail

    def resolve_app_notifications(mut self, app_id: Uuid, key: AppKey) raises:
        if self.fail:
            raise Error("notifications down")
        self.calls.append(String("notify ") + String(key) + " " + String(app_id))


def _rt() raises -> Rt:
    return Rt.new(NoopSink(_placeholder=UInt8(0)))


def _sql() raises -> Sql:
    var rt = _rt()
    ref reactor = rt.reactor()
    return Sql(migrate[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor))


def _id(n: Int) raises -> Uuid:
    """A fixed UUID whose last group ends in the decimal digits of `n`."""
    var tail = String(n)
    while tail.byte_length() < 12:
        tail = "0" + tail.copy()
    return from_hyphenated("019a0000-0000-7000-8000-" + tail)


def _record(
    env: StaticString, name: StaticString, description: StaticString = "The documentation site.", org: StaticString = ORG
) raises -> AppRecord:
    return parse_record(
        String('{"name":"')
        + name
        + '","environment_id":"'
        + env
        + '","organization_id":"'
        + org
        + '","display_name":"Docs","description":"'
        + description
        + '","url":"https://docs.demo.example/","owner":{"team":"'
        + ORG
        + '"},"notification_kinds":[],"health_url":"https://docs.demo.example/","settings":[]}'
    )


def _key(env: StaticString, name: StaticString) -> AppKey:
    return AppKey(environment_id=String(env), name=String(name))


def _by() -> ChangedBy:
    return ChangedBy.person(String(PERSON))


def _register[
    S: RegistryStore
](mut store: S, mut reactor: Reactor[Rt.Sink], id: Int, record: AppRecord, now: Int64 = T0) raises -> Envelope:
    var r = store.register[Rt](reactor, _id(id), record, _by(), now)
    assert_true(r.wrote)
    return r.envelope.copy()


def _history[S: RegistryStore](mut store: S, mut reactor: Reactor[Rt.Sink], key: AppKey) raises -> List[Envelope]:
    return store.versions[Rt](reactor, key, 0, PAGE_MAX_LIMIT).versions.copy()


def _refusal_register[
    S: RegistryStore
](mut store: S, mut reactor: Reactor[Rt.Sink], id: Int, record: AppRecord) raises -> RegistryError:
    var app_id = _id(id)
    try:
        _ = store.register[Rt](reactor, app_id, record, _by(), T1)
    except e:
        return e^
    return RegistryError(StaticString("none"), String("no refusal"))


def _refusal_update[
    S: RegistryStore
](mut store: S, mut reactor: Reactor[Rt.Sink], base: Int64, record: AppRecord) raises -> RegistryError:
    try:
        _ = store.update[Rt](reactor, base, record, _by(), T2)
    except e:
        return e^
    return RegistryError(StaticString("none"), String("no refusal"))


def _refusal_get[
    S: RegistryStore
](mut store: S, mut reactor: Reactor[Rt.Sink], key: AppKey, version: Optional[Int64]) raises -> RegistryError:
    try:
        _ = store.get[Rt](reactor, key, version)
    except e:
        return e^
    return RegistryError(StaticString("none"), String("no refusal"))


def _refusal_list[S: RegistryStore](mut store: S, mut reactor: Reactor[Rt.Sink], limit: Int) raises -> RegistryError:
    try:
        _ = store.list[Rt](reactor, String("demo"), False, None, limit)
    except e:
        return e^
    return RegistryError(StaticString("none"), String("no refusal"))


def _refusal_versions[
    S: RegistryStore
](mut store: S, mut reactor: Reactor[Rt.Sink], key: AppKey, after: Int64, limit: Int) raises -> RegistryError:
    try:
        _ = store.versions[Rt](reactor, key, after, limit)
    except e:
        return e^
    return RegistryError(StaticString("none"), String("no refusal"))


def _names(page: List[Envelope]) -> String:
    var out = String()
    for i in range(len(page)):
        if i > 0:
            out += ","
        out += page[i].record.name
    return out^


# ---- register ----


def _register_stores_version_1[S: RegistryStore](var store: S) raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var record = _record("demo", "docs")
    var r = store.register[Rt](reactor, _id(1), record, _by(), T0)
    assert_true(r.wrote)
    assert_true(r.envelope.app_id == _id(1))
    assert_equal(r.envelope.version, 1)
    assert_false(r.envelope.retired)
    assert_true(r.envelope.changed_by == ChangedBy.person(String(PERSON)))
    assert_equal(r.envelope.changed_at_us, T0)
    assert_true(r.envelope.record == record)
    assert_true(store.get[Rt](reactor, _key("demo", "docs"), None) == r.envelope)
    assert_true(store.get[Rt](reactor, _key("demo", "docs"), Optional[Int64](1)) == r.envelope)


def test_register_stores_version_1() raises:
    _register_stores_version_1(MemoryRegistryStore())
    _register_stores_version_1(_sql())


def _register_repeat_keeps_version_1[S: RegistryStore](var store: S) raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var first = _register(store, reactor, 1, _record("demo", "docs"))
    # A retry under a fresh app id after a lost reply: the stored app stands.
    var again = store.register[Rt](reactor, _id(2), _record("demo", "docs"), _by(), T1)
    assert_false(again.wrote)
    assert_true(again.envelope == first)
    assert_equal(len(_history(store, reactor, _key("demo", "docs"))), 1)


def test_register_repeat_keeps_version_1() raises:
    _register_repeat_keeps_version_1(MemoryRegistryStore())
    _register_repeat_keeps_version_1(_sql())


def _register_refusals[S: RegistryStore](var store: S) raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var first = _register(store, reactor, 1, _record("demo", "docs"))
    var taken = _refusal_register(store, reactor, 2, _record("demo", "docs", "Another description."))
    assert_equal(taken.code, String(NAME_TAKEN))
    assert_equal(len(_history(store, reactor, _key("demo", "docs"))), 1)

    var issuer = FakeIssuer()
    var notifier = FakeNotifier()
    _ = store.retire[Rt](reactor, issuer, notifier, _key("demo", "docs"), _by(), T1)
    # The name is never reused, not even with the record it had.
    assert_equal(_refusal_register(store, reactor, 2, _record("demo", "docs")).code, String(NAME_RETIRED))
    assert_equal(_refusal_register(store, reactor, 2, _record("demo", "docs", "New.")).code, String(NAME_RETIRED))
    assert_equal(len(_history(store, reactor, _key("demo", "docs"))), 2)

    # An app id is never reused either.
    var reused = _refusal_register(store, reactor, 1, _record("demo", "ledger"))
    assert_equal(reused.code, String(INTERNAL))
    assert_equal(_refusal_get(store, reactor, _key("demo", "ledger"), None).code, String(APP_NOT_FOUND))
    assert_true(store.get[Rt](reactor, _key("demo", "docs"), Optional[Int64](1)) == first)


def test_register_refusals() raises:
    _register_refusals(MemoryRegistryStore())
    _register_refusals(_sql())


def _key_is_environment_and_name[S: RegistryStore](var store: S) raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var demo = _register(store, reactor, 1, _record("demo", "docs"))
    var prod = _register(store, reactor, 2, _record("prod", "docs"))
    _ = store.update[Rt](reactor, 1, _record("prod", "docs", "Changed."), _by(), T1)
    assert_true(store.get[Rt](reactor, _key("demo", "docs"), None) == demo)
    var prod_now = store.get[Rt](reactor, _key("prod", "docs"), None)
    assert_equal(prod_now.version, 2)
    assert_true(prod_now.app_id == prod.app_id)
    assert_equal(len(_history(store, reactor, _key("demo", "docs"))), 1)
    assert_equal(len(_history(store, reactor, _key("prod", "docs"))), 2)


def test_key_is_environment_and_name() raises:
    _key_is_environment_and_name(MemoryRegistryStore())
    _key_is_environment_and_name(_sql())


def _register_checks_the_record[S: RegistryStore](var store: S) raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var bad = _record("demo", "docs")
    bad.name = String("Docs")
    var refused = _refusal_register(store, reactor, 1, bad)
    assert_equal(refused.code, String(INVALID_VALUE))
    assert_equal(refused.field, String("/name"))
    assert_equal(_refusal_get(store, reactor, _key("demo", "Docs"), None).code, String(APP_NOT_FOUND))
    assert_equal(len(store.list[Rt](reactor, String("demo"), True, None, PAGE_MAX_LIMIT).apps), 0)


def test_register_checks_the_record() raises:
    _register_checks_the_record(MemoryRegistryStore())
    _register_checks_the_record(_sql())


# ---- update ----


def _update_at_current_version_appends[S: RegistryStore](var store: S) raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var v1 = _register(store, reactor, 1, _record("demo", "docs"))
    var changed = _record("demo", "docs", "Version two.")
    var r = store.update[Rt](reactor, 1, changed, ChangedBy.person(String(ORG)), T1)
    assert_true(r.wrote)
    assert_equal(r.envelope.version, 2)
    assert_true(r.envelope.app_id == v1.app_id)
    assert_true(r.envelope.record == changed)
    assert_equal(r.envelope.changed_at_us, T1)
    assert_true(r.envelope.changed_by == ChangedBy.person(String(ORG)))
    var v3 = store.update[Rt](reactor, 2, _record("demo", "docs", "Version three."), _by(), T2)
    assert_equal(v3.envelope.version, 3)
    # History is never edited: every version reads back as it was stored.
    assert_true(store.get[Rt](reactor, _key("demo", "docs"), Optional[Int64](1)) == v1)
    assert_true(store.get[Rt](reactor, _key("demo", "docs"), Optional[Int64](2)) == r.envelope)
    var history = _history(store, reactor, _key("demo", "docs"))
    assert_equal(len(history), 3)
    assert_true(history[0] == v1)
    assert_true(history[1] == r.envelope)
    assert_true(history[2] == v3.envelope)
    assert_true(store.get[Rt](reactor, _key("demo", "docs"), None) == v3.envelope)


def test_update_at_current_version_appends() raises:
    _update_at_current_version_appends(MemoryRegistryStore())
    _update_at_current_version_appends(_sql())


def _update_keeps_an_equal_record[S: RegistryStore](var store: S) raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = _register(store, reactor, 1, _record("demo", "docs"))
    var v2 = store.update[Rt](reactor, 1, _record("demo", "docs", "Two."), _by(), T1).envelope.copy()
    # The same change again from the version it was made on: a retry after a
    # lost reply.
    var retry = store.update[Rt](reactor, 1, _record("demo", "docs", "Two."), _by(), T2)
    assert_false(retry.wrote)
    assert_true(retry.envelope == v2)
    var same = store.update[Rt](reactor, 2, _record("demo", "docs", "Two."), _by(), T2)
    assert_false(same.wrote)
    assert_true(same.envelope == v2)
    assert_equal(len(_history(store, reactor, _key("demo", "docs"))), 2)


def test_update_keeps_an_equal_record() raises:
    _update_keeps_an_equal_record(MemoryRegistryStore())
    _update_keeps_an_equal_record(_sql())


def _update_older_base_conflicts[S: RegistryStore](var store: S) raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = _register(store, reactor, 1, _record("demo", "docs"))
    # Two writers read version 1; the first one's change lands as version 2.
    var first = store.update[Rt](reactor, 1, _record("demo", "docs", "First writer."), _by(), T1)
    assert_equal(first.envelope.version, 2)
    var second = _refusal_update(store, reactor, 1, _record("demo", "docs", "Second writer."))
    assert_equal(second.code, String(VERSION_CONFLICT))
    assert_true(Bool(second.current_version))
    assert_equal(second.current_version.value(), 2)
    assert_equal(second.message, String("the record changed since version 1; read version 2 and send the change again"))
    assert_true(store.get[Rt](reactor, _key("demo", "docs"), None) == first.envelope)
    assert_equal(len(_history(store, reactor, _key("demo", "docs"))), 2)
    # Read again, change again: the second writer's change lands as version 3.
    var again = store.update[Rt](reactor, 2, _record("demo", "docs", "Second writer."), _by(), T3)
    assert_equal(again.envelope.version, 3)


def test_update_older_base_conflicts() raises:
    _update_older_base_conflicts(MemoryRegistryStore())
    _update_older_base_conflicts(_sql())


def _update_refusals_in_order[S: RegistryStore](var store: S) raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var bad = _record("demo", "docs")
    bad.name = String("Docs")
    # base_version is checked before the record.
    var under = _refusal_update(store, reactor, 0, bad)
    assert_equal(under.code, String(INVALID_VALUE))
    assert_equal(under.field, String("/base_version"))
    assert_equal(_refusal_update(store, reactor, -1, _record("demo", "docs")).field, String("/base_version"))
    var checked = _refusal_update(store, reactor, 1, bad)
    assert_equal(checked.code, String(INVALID_VALUE))
    assert_equal(checked.field, String("/record/name"))

    assert_equal(_refusal_update(store, reactor, 1, _record("demo", "docs")).code, String(APP_NOT_FOUND))

    _ = _register(store, reactor, 1, _record("demo", "docs"))
    # organization_id is checked before the base_version rule.
    var moved = _refusal_update(store, reactor, 9, _record("demo", "docs", org=OTHER_ORG))
    assert_equal(moved.code, String(IMMUTABLE_FIELD))
    assert_equal(moved.field, String("/record/organization_id"))
    var above = _refusal_update(store, reactor, 2, _record("demo", "docs"))
    assert_equal(above.code, String(INVALID_VALUE))
    assert_equal(above.field, String("/base_version"))
    assert_false(Bool(above.current_version))

    var issuer = FakeIssuer()
    var notifier = FakeNotifier()
    _ = store.retire[Rt](reactor, issuer, notifier, _key("demo", "docs"), _by(), T1)
    # app_retired comes before every stored-state check that follows it, so a
    # retry that arrives after a Retire is refused, whatever it sends.
    assert_equal(_refusal_update(store, reactor, 1, _record("demo", "docs")).code, String(APP_RETIRED))
    assert_equal(_refusal_update(store, reactor, 2, _record("demo", "docs", "New.")).code, String(APP_RETIRED))
    assert_equal(_refusal_update(store, reactor, 9, _record("demo", "docs", org=OTHER_ORG)).code, String(APP_RETIRED))
    assert_equal(len(_history(store, reactor, _key("demo", "docs"))), 2)


def test_update_refusals_in_order() raises:
    _update_refusals_in_order(MemoryRegistryStore())
    _update_refusals_in_order(_sql())


# ---- retire ----


def _retire_appends_and_passes_on[S: RegistryStore](var store: S) raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var v1 = _register(store, reactor, 7, _record("demo", "docs"))
    var v2 = store.update[Rt](reactor, 1, _record("demo", "docs", "Two."), _by(), T1).envelope.copy()
    var issuer = FakeIssuer()
    var notifier = FakeNotifier()
    var r = store.retire[Rt](reactor, issuer, notifier, _key("demo", "docs"), ChangedBy.person(String(ORG)), T2)
    assert_true(r.retired_now)
    assert_false(Bool(r.pass_on_failure))
    assert_equal(r.envelope.version, 3)
    assert_true(r.envelope.retired)
    assert_true(r.envelope.app_id == v1.app_id)
    assert_true(r.envelope.record == v2.record)
    assert_equal(r.envelope.changed_at_us, T2)
    assert_true(r.envelope.changed_by == ChangedBy.person(String(ORG)))
    assert_equal(len(issuer.calls), 1)
    assert_equal(issuer.calls[0], String("issuer demo/docs 019a0000-0000-7000-8000-000000000007"))
    assert_equal(len(notifier.calls), 1)
    assert_equal(notifier.calls[0], String("notify demo/docs 019a0000-0000-7000-8000-000000000007"))
    # Retire keeps the history.
    var history = _history(store, reactor, _key("demo", "docs"))
    assert_equal(len(history), 3)
    assert_true(history[0] == v1)
    assert_true(history[1] == v2)
    assert_true(history[2] == r.envelope)
    assert_true(store.get[Rt](reactor, _key("demo", "docs"), None) == r.envelope)
    assert_equal(store.pass_on_retired[Rt](reactor, issuer, notifier), 0)
    assert_equal(len(issuer.calls), 1)


def test_retire_appends_and_passes_on() raises:
    _retire_appends_and_passes_on(MemoryRegistryStore())
    _retire_appends_and_passes_on(_sql())


def _retire_repeat_and_unknown[S: RegistryStore](var store: S) raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = _register(store, reactor, 1, _record("demo", "docs"))
    var issuer = FakeIssuer()
    var notifier = FakeNotifier()
    var first = store.retire[Rt](reactor, issuer, notifier, _key("demo", "docs"), _by(), T1)
    var again = store.retire[Rt](reactor, issuer, notifier, _key("demo", "docs"), _by(), T2)
    assert_false(again.retired_now)
    assert_false(Bool(again.pass_on_failure))
    assert_true(again.envelope == first.envelope)
    assert_equal(len(_history(store, reactor, _key("demo", "docs"))), 2)
    assert_equal(len(issuer.calls), 1)
    assert_equal(len(notifier.calls), 1)

    var code = String()
    try:
        _ = store.retire[Rt](reactor, issuer, notifier, _key("demo", "ledger"), _by(), T2)
    except e:
        code = e.code.copy()
    assert_equal(code, String(APP_NOT_FOUND))
    assert_equal(len(issuer.calls), 1)
    assert_equal(len(notifier.calls), 1)


def test_retire_repeat_and_unknown() raises:
    _retire_repeat_and_unknown(MemoryRegistryStore())
    _retire_repeat_and_unknown(_sql())


def _retire_with_failing_ports[S: RegistryStore](var store: S) raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = _register(store, reactor, 1, _record("demo", "docs"))
    _ = _register(store, reactor, 2, _record("demo", "blog"))
    _ = _register(store, reactor, 3, _record("demo", "wiki"))
    var down = FakeIssuer(fail=True)
    var notifier = FakeNotifier()
    var r = store.retire[Rt](reactor, down, notifier, _key("demo", "docs"), _by(), T1)
    # The app is retired although the issuer did not take the call; the
    # notification port is not called before the issuer took it.
    assert_true(r.retired_now)
    assert_true(r.envelope.retired)
    assert_equal(r.pass_on_failure.value(), String("issuer down"))
    assert_equal(len(notifier.calls), 0)
    assert_true(store.get[Rt](reactor, _key("demo", "docs"), None).retired)

    var issuer = FakeIssuer()
    var quiet = FakeNotifier(fail=True)
    var b = store.retire[Rt](reactor, issuer, quiet, _key("demo", "blog"), _by(), T1)
    assert_equal(b.pass_on_failure.value(), String("notifications down"))
    assert_equal(len(issuer.calls), 1)
    # The third app passes on at once and is never retried.
    _ = store.retire[Rt](reactor, issuer, notifier, _key("demo", "wiki"), _by(), T1)
    assert_equal(len(issuer.calls), 2)

    # A repeat Retire of an app still waiting stores nothing, calls no port
    # and leaves the retirement to pass_on_retired.
    var repeat = store.retire[Rt](reactor, issuer, quiet, _key("demo", "blog"), _by(), T2)
    assert_false(repeat.retired_now)
    assert_false(Bool(repeat.pass_on_failure))
    assert_equal(repeat.envelope.version, 2)
    assert_equal(len(issuer.calls), 2)

    # Retried while the notification service is still down: both stay.
    assert_equal(store.pass_on_retired[Rt](reactor, issuer, quiet), 2)
    assert_equal(len(issuer.calls), 4)
    # Retried once it is back: in key order, blog before docs; both pass on.
    issuer.calls = List[String]()
    notifier.calls = List[String]()
    assert_equal(store.pass_on_retired[Rt](reactor, issuer, notifier), 0)
    assert_equal(len(issuer.calls), 2)
    assert_equal(issuer.calls[0], String("issuer demo/blog 019a0000-0000-7000-8000-000000000002"))
    assert_equal(issuer.calls[1], String("issuer demo/docs 019a0000-0000-7000-8000-000000000001"))
    assert_equal(len(notifier.calls), 2)
    assert_equal(notifier.calls[0], String("notify demo/blog 019a0000-0000-7000-8000-000000000002"))
    assert_equal(notifier.calls[1], String("notify demo/docs 019a0000-0000-7000-8000-000000000001"))
    # Nothing is left to pass on, and the retirements added no version.
    assert_equal(store.pass_on_retired[Rt](reactor, issuer, notifier), 0)
    assert_equal(len(issuer.calls), 2)
    assert_equal(len(_history(store, reactor, _key("demo", "docs"))), 2)


def test_retire_with_failing_ports() raises:
    _retire_with_failing_ports(MemoryRegistryStore())
    _retire_with_failing_ports(_sql())


# ---- reads ----


def _get_refusals[S: RegistryStore](var store: S) raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    assert_equal(_refusal_get(store, reactor, _key("demo", "docs"), None).code, String(APP_NOT_FOUND))
    assert_equal(_refusal_get(store, reactor, _key("demo", "docs"), Optional[Int64](1)).code, String(APP_NOT_FOUND))
    _ = _register(store, reactor, 1, _record("demo", "docs"))
    var missing = _refusal_get(store, reactor, _key("demo", "docs"), Optional[Int64](2))
    assert_equal(missing.code, String(VERSION_NOT_FOUND))
    assert_equal(missing.param, String("version"))
    var zero = _refusal_get(store, reactor, _key("demo", "docs"), Optional[Int64](0))
    assert_equal(zero.code, String(INVALID_PARAM))
    assert_equal(zero.param, String("version"))
    # The other environment has no app of that name.
    assert_equal(_refusal_get(store, reactor, _key("prod", "docs"), None).code, String(APP_NOT_FOUND))


def test_get_refusals() raises:
    _get_refusals(MemoryRegistryStore())
    _get_refusals(_sql())


def _list_order_filter_and_pages[S: RegistryStore](var store: S) raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var empty = store.list[Rt](reactor, String("demo"), True, None, 1)
    assert_equal(len(empty.apps), 0)
    assert_false(Bool(empty.next_after))
    # Registered out of order; `-` sorts before every letter and digit.
    _ = _register(store, reactor, 1, _record("demo", "abc"))
    _ = _register(store, reactor, 2, _record("demo", "ab-c"))
    _ = _register(store, reactor, 3, _record("demo", "zz"))
    _ = _register(store, reactor, 4, _record("demo", "ab9"))
    _ = _register(store, reactor, 5, _record("prod", "ab"))
    _ = store.update[Rt](reactor, 1, _record("demo", "abc", "Two."), _by(), T1)
    var issuer = FakeIssuer()
    var notifier = FakeNotifier()
    _ = store.retire[Rt](reactor, issuer, notifier, _key("demo", "ab9"), _by(), T1)

    var active = store.list[Rt](reactor, String("demo"), False, None, PAGE_MAX_LIMIT)
    assert_equal(_names(active.apps), String("ab-c,abc,zz"))
    assert_false(Bool(active.next_after))
    # Each app appears at its current version.
    assert_equal(active.apps[1].version, 2)
    var all = store.list[Rt](reactor, String("demo"), True, None, PAGE_MAX_LIMIT)
    assert_equal(_names(all.apps), String("ab-c,ab9,abc,zz"))
    assert_true(all.apps[1].retired)
    assert_equal(_names(store.list[Rt](reactor, String("prod"), True, None, 5).apps), String("ab"))

    # Pages of two: a full page names its last app; the last page names none.
    var p1 = store.list[Rt](reactor, String("demo"), True, None, 2)
    assert_equal(_names(p1.apps), String("ab-c,ab9"))
    assert_equal(p1.next_after.value(), String("ab9"))
    var p2 = store.list[Rt](reactor, String("demo"), True, p1.next_after, 2)
    assert_equal(_names(p2.apps), String("abc,zz"))
    assert_false(Bool(p2.next_after))
    var tail = store.list[Rt](reactor, String("demo"), False, Optional[String](String("ab")), 1)
    assert_equal(_names(tail.apps), String("ab-c"))
    assert_equal(tail.next_after.value(), String("ab-c"))
    var past = store.list[Rt](reactor, String("demo"), True, Optional[String](String("zz")), 2)
    assert_equal(len(past.apps), 0)
    assert_false(Bool(past.next_after))

    var zero = _refusal_list(store, reactor, 0)
    assert_equal(zero.code, String(INVALID_PARAM))
    assert_equal(zero.param, String("limit"))
    assert_equal(_refusal_list(store, reactor, PAGE_MAX_LIMIT + 1).code, String(INVALID_PARAM))


def test_list_order_filter_and_pages() raises:
    _list_order_filter_and_pages(MemoryRegistryStore())
    _list_order_filter_and_pages(_sql())


def _versions_pages[S: RegistryStore](var store: S) raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    assert_equal(_refusal_versions(store, reactor, _key("demo", "docs"), 0, 1).code, String(APP_NOT_FOUND))
    _ = _register(store, reactor, 1, _record("demo", "docs"))
    _ = store.update[Rt](reactor, 1, _record("demo", "docs", "Two."), _by(), T1)
    _ = store.update[Rt](reactor, 2, _record("demo", "docs", "Three."), _by(), T2)
    var p1 = store.versions[Rt](reactor, _key("demo", "docs"), 0, 2)
    assert_equal(len(p1.versions), 2)
    assert_equal(p1.versions[0].version, 1)
    assert_equal(p1.versions[1].version, 2)
    assert_equal(p1.next_after.value(), 2)
    var p2 = store.versions[Rt](reactor, _key("demo", "docs"), p1.next_after.value(), 2)
    assert_equal(len(p2.versions), 1)
    assert_equal(p2.versions[0].version, 3)
    assert_equal(p2.versions[0].record.description, String("Three."))
    assert_false(Bool(p2.next_after))
    var exact = store.versions[Rt](reactor, _key("demo", "docs"), 0, 3)
    assert_equal(len(exact.versions), 3)
    assert_false(Bool(exact.next_after))
    var past = store.versions[Rt](reactor, _key("demo", "docs"), 3, 2)
    assert_equal(len(past.versions), 0)
    assert_false(Bool(past.next_after))

    var cursor = _refusal_versions(store, reactor, _key("demo", "docs"), -1, 2)
    assert_equal(cursor.code, String(INVALID_CURSOR))
    assert_equal(cursor.param, String("cursor"))
    assert_equal(_refusal_versions(store, reactor, _key("demo", "docs"), 0, 0).code, String(INVALID_PARAM))
    assert_equal(
        _refusal_versions(store, reactor, _key("demo", "docs"), 0, PAGE_MAX_LIMIT + 1).code, String(INVALID_PARAM)
    )


def test_versions_pages() raises:
    _versions_pages(MemoryRegistryStore())
    _versions_pages(_sql())


def test_values_write_themselves() raises:
    var conflict = RegistryError(VERSION_CONFLICT, String("the record changed"))
    assert_equal(String(conflict), String("version_conflict: the record changed"))
    assert_equal(String(_key("demo", "docs")), String("demo/docs"))
    var by = ChangedBy.app(String("registry"))
    assert_equal(by.kind, String(CHANGED_BY_APP))
    assert_equal(by.id, String("registry"))
    assert_false(by == _by())
    var envelope = Envelope(
        app_id=Uuid(), version=1, retired=False, changed_by=by^, changed_at_us=T0, record=_record("demo", "docs")
    )
    assert_equal(envelope.state(), STATE_ACTIVE)
    assert_true(envelope.key() == _key("demo", "docs"))
    assert_false(envelope.key() == _key("demo", "blog"))
    envelope.retired = True
    assert_equal(envelope.state(), STATE_RETIRED)


def main() raises:
    test_register_stores_version_1()
    test_register_repeat_keeps_version_1()
    test_register_refusals()
    test_key_is_environment_and_name()
    test_register_checks_the_record()
    test_update_at_current_version_appends()
    test_update_keeps_an_equal_record()
    test_update_older_base_conflicts()
    test_update_refusals_in_order()
    test_retire_appends_and_passes_on()
    test_retire_repeat_and_unknown()
    test_retire_with_failing_ports()
    test_get_refusals()
    test_list_order_filter_and_pages()
    test_versions_pages()
    test_values_write_themselves()
    print("PASS app_registry test_conformance")
