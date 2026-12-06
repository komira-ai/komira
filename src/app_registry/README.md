# app_registry

The app registry's store: every version of every app's registration record
(the record is [`app_record`](https://github.com/komira-ai/komira/blob/main/src/app_record/README.md)'s),
kept append-only. The calls it serves and their rules are in
[docs/design/app_integration_framework.md](https://github.com/komira-ai/komira/blob/main/docs/design/app_integration_framework.md),
"The v1 wire".

- `RegistryStore` is the trait: `register`, `update`, `retire`,
  `pass_on_retired`, `get`, `list` and `versions`.
- `MemoryRegistryStore` keeps the apps in memory. `DbRegistryStore[DB]` keeps
  them on a `db` `Database`: Postgres through `db_postgres.PgDatabase`, or
  SQLite; `migrate` applies its tables.
- An app is found by its `AppKey`, `(environment_id, name)`. Each write
  appends a version: Register stores version 1, an Update that changes the
  record stores `n + 1` only when its `base_version` is the current version
  (an older one is `version_conflict`), and Retire stores `n + 1` with the
  record unchanged and the app retired. No version is ever edited, a retired
  app keeps its history, and an app name and an app id are never reused.
- Retire passes the retirement on through two ports, `IssuerPort` (the
  issuer stops minting tokens for the app) and `NotificationPort` (the app's
  live notifications are resolved). A port that fails leaves the app retired
  and the retirement waiting for `pass_on_retired`.
- Every refusal is a `RegistryError` with the registry's error code. The store
  checks each record with `check_record` before it stores it. It reads no
  clock and draws no id: the caller gives both.

Every example below runs as a test when the package is built.

## Register, update, read the history

```mojo module
from std.testing import assert_equal, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from app_record import AppRecord, parse_record
from db import from_hyphenated
from app_registry import AppKey, ChangedBy, MemoryRegistryStore, VERSION_CONFLICT

comptime Rt = BlockingRuntime[NoopSink]


def docs(description: String) raises -> AppRecord:
    return parse_record(
        String('{"name":"docs","environment_id":"demo",')
        + '"organization_id":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90",'
        + '"display_name":"Docs","description":"'
        + description
        + '","url":"https://docs.demo.example/",'
        + '"owner":{"team":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"},'
        + '"notification_kinds":[],"health_url":"https://docs.demo.example/","settings":[]}'
    )


def main() raises:
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var store = MemoryRegistryStore()
    var person = ChangedBy.person(String("0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"))
    var app_id = from_hyphenated("8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06")

    var first = store.register[Rt](reactor, app_id, docs("The documentation site."), person, 1790000000000000)
    assert_true(first.wrote)
    assert_equal(first.envelope.version, 1)

    # An update from the current version stores version 2.
    var second = store.update[Rt](reactor, 1, docs("The product documentation."), person, 1790000060000000)
    assert_equal(second.envelope.version, 2)

    # An update from version 1 with another record is refused: version 2 came first.
    var code = String()
    var current = Int64(0)
    var another = docs("Another change.")
    try:
        _ = store.update[Rt](reactor, 1, another, person, 1790000120000000)
    except e:
        code = e.code.copy()
        current = e.current_version.value()
    assert_equal(code, String(VERSION_CONFLICT))
    assert_equal(current, 2)

    # Version 1 reads back exactly as it was stored.
    var key = AppKey(environment_id=String("demo"), name=String("docs"))
    var v1 = store.get[Rt](reactor, key, Optional[Int64](1))
    assert_equal(v1.record.description, String("The documentation site."))
    assert_equal(len(store.versions[Rt](reactor, key, 0, 50).versions), 2)
```

## Retire

```mojo module
from std.testing import assert_equal, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from app_record import parse_record
from db import Uuid, from_hyphenated
from app_registry import AppKey, ChangedBy, IssuerPort, MemoryRegistryStore, NotificationPort

comptime Rt = BlockingRuntime[NoopSink]


struct Issuer(IssuerPort):
    var disabled: Int

    def __init__(out self):
        self.disabled = 0

    def disable_app(mut self, app_id: Uuid, key: AppKey) raises:
        self.disabled += 1


struct Notifications(NotificationPort):
    var up: Bool

    def __init__(out self, up: Bool):
        self.up = up

    def resolve_app_notifications(mut self, app_id: Uuid, key: AppKey) raises:
        if not self.up:
            raise Error("the notification service is down")


def main() raises:
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var store = MemoryRegistryStore()
    var person = ChangedBy.person(String("0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"))
    var record = parse_record(
        String('{"name":"docs","environment_id":"demo",')
        + '"organization_id":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90",'
        + '"display_name":"Docs","description":"The documentation site.",'
        + '"url":"https://docs.demo.example/",'
        + '"owner":{"team":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"},'
        + '"notification_kinds":[],"health_url":"https://docs.demo.example/","settings":[]}'
    )
    _ = store.register[Rt](
        reactor, from_hyphenated("8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"), record, person, 1790000000000000
    )

    var issuer = Issuer()
    var down = Notifications(up=False)
    var key = AppKey(environment_id=String("demo"), name=String("docs"))
    var retired = store.retire[Rt](reactor, issuer, down, key, person, 1790000060000000)
    # The app is retired at version 2 although its notifications are not resolved yet.
    assert_equal(retired.envelope.version, 2)
    assert_true(retired.envelope.retired)
    assert_equal(retired.pass_on_failure.value(), String("the notification service is down"))

    # Passed on once the notification service is back.
    var up = Notifications(up=True)
    assert_equal(store.pass_on_retired[Rt](reactor, issuer, up), 0)
    assert_equal(issuer.disabled, 2)
```

## List a page at a time

`list` gives the current versions of one environment's apps in name order,
`limit` at a time; `next_after` names where the next page starts and is
empty on the last page. Retired apps are left out unless asked for.

```mojo module
from std.testing import assert_equal, assert_false
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from app_record import AppRecord, parse_record
from db import from_hyphenated
from app_registry import ChangedBy, MemoryRegistryStore

comptime Rt = BlockingRuntime[NoopSink]


def app(name: String) raises -> AppRecord:
    return parse_record(
        String('{"name":"')
        + name
        + '","environment_id":"demo",'
        + '"organization_id":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90",'
        + '"display_name":"An app","description":"An app of the demo environment.",'
        + '"url":"https://apps.demo.example/",'
        + '"owner":{"team":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"},'
        + '"notification_kinds":[],"health_url":"https://apps.demo.example/","settings":[]}'
    )


def main() raises:
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var store = MemoryRegistryStore()
    var person = ChangedBy.person(String("0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"))
    var wiki = app("wiki")
    var docs = app("docs")
    var ledger = app("ledger")
    _ = store.register[Rt](reactor, from_hyphenated("019a0000-0000-7000-8000-000000000003"), wiki, person, 1790000000000000)
    _ = store.register[Rt](reactor, from_hyphenated("019a0000-0000-7000-8000-000000000001"), docs, person, 1790000000000000)
    _ = store.register[Rt](reactor, from_hyphenated("019a0000-0000-7000-8000-000000000002"), ledger, person, 1790000000000000)

    # Two at a time, in name order.
    var first = store.list[Rt](reactor, String("demo"), False, None, 2)
    assert_equal(len(first.apps), 2)
    assert_equal(first.apps[0].record.name, String("docs"))
    assert_equal(first.apps[1].record.name, String("ledger"))
    assert_equal(first.next_after.value(), String("ledger"))
    var second = store.list[Rt](reactor, String("demo"), False, first.next_after, 2)
    assert_equal(len(second.apps), 1)
    assert_equal(second.apps[0].record.name, String("wiki"))
    assert_false(Bool(second.next_after))
```

## On a database

`DbRegistryStore` takes any `db` `Database`: `db_postgres.PgDatabase` in a
service, SQLite in the package's tests. `migrate` applies its tables once (a
second run applies nothing); `database` borrows the database and
`into_database` hands it back, so a new store over it reads every stored
version. A sketch (this package does not depend on a driver, so it does not
run here; `tests/test_db_store.mojo` runs the same calls on SQLite):

```text
var db = migrate[Rt, PgDatabase](pg_database, reactor)
var store = DbRegistryStore[PgDatabase](db^)
_ = store.register[Rt](reactor, app_id, record, changed_by, now_us)
var page = store.list[Rt](reactor, String("demo"), False, None, 50)
var again = DbRegistryStore[PgDatabase](store^.into_database())
```
