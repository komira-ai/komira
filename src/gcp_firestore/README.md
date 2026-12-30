# `gcp_firestore`

## Responsibility

Cloud Firestore as a document store, written on two clients generated at
build time from the pinned googleapis protos (nothing of them is copied
here):

- `komira_gcp_firestore_v1` (`:komira_gcp_firestore_v1`): BatchGetDocuments,
  Commit and RunQuery over REST.
- `komira_gcp_firestore_listen` (`:komira_gcp_firestore_listen`): the Listen
  messages and the gRPC call.

The methods are the ones Google's own Firestore client libraries use for the
same work: a document is read with BatchGetDocuments, written (created,
replaced, conditionally updated, deleted) with Commit, queried with RunQuery
and watched with Listen. This package writes and parses no Firestore wire
byte itself; it builds the generated messages and maps a failed call onto a
typed error by its `google.rpc.Code`, never by its message text.

The package's `__init__.mojo` exports nothing: import from its modules.

- `firestore_value`: the document value model. `FsValue` is one Firestore
  value (string, integer, double, boolean, null, timestamp, bytes,
  reference, geo point, array, map), with its REST JSON form
  (`serialize_fs_value`, `parse_fs_fields`) and its mapping onto
  rowcell's `RowCell` (`fs_value_to_row_cell`): an integer beyond
  Int64 becomes its exact decimal text, never a wrapped number, and a nested
  array or map its JSON text.
- `firestore_client`: `FirestoreClient[C, S]`, with `get_document`,
  `create_document`, `patch_document`, `delete_document`, `run_query`, and the
  two atomic conditional writes `create_if_absent` and `update_if_unchanged`.
  Each of these sends on the caller's reactor: it is generic over
  `[RT: Runtime]` and takes `mut reactor: Reactor[RT.Sink]` first, as in
  `client.get_document[RT](reactor, ...)`; the client starts no runtime of its own.
  A failure a caller acts on is typed: `is_not_found_error`,
  `is_already_exists_error`, `is_precondition_failed_error` (a lost
  compare-and-set: re-read and retry), `is_database_precondition_error` (a
  missing composite index: never retry) and `is_database_absent_error` (the
  database does not exist: a configuration fault, never "no data"). Production
  auth is gcp_core's Application Default Credentials
  (`firestore_adc_token_source[RT](http_config, reactor)`,
  `firestore_cloud_client[RT](project, database, http_config, reactor)`),
  which start no runtime and take the reactor of the caller's runtime.
- `firestore_endpoint`: where the client dials, the public endpoint or an
  emulator (`parse_firestore_endpoint`, `FirestoreEndpoint`).
- `document_store`: the key-value `DocumentStore` trait (get, put, delete,
  query) and `FirestoreDocumentStore`, its Firestore conformer. A get of an
  absent key is `None` and a delete of one is a no-op, not an error.
- `firestore_conditional_store` (with `firestore_store_errors`):
  objectstore's `ConditionalWriteStore` on Firestore.
- The change stream: the Listen watch (`firestore_listen_client` over
  `firestore_listen_proto`) and a snapshotter change-stream listener
  over it (`firestore_watch_*`, `firestore_cdc_cursor`).
- Test doubles: `firestore_scripted`'s `ScriptedFirestore` answers each
  request from a queue and records what was sent; `firestore_fake`'s
  `ExchangeConnector` passes each request to a stateful handler.

The package reads no environment, and none of its tests open a network
connection or need credentials or the emulator.

## Examples

Every example below runs as a test when the package is built, against
`ScriptedFirestore`: nothing leaves the process.

Values, and how a document's fields read as cells. An integer is carried as
decimal text (as on Firestore's wire); one that fits Int64 becomes a LONG
cell, and one that does not keeps its exact digits as a STRING cell:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from gcp_firestore.firestore_value import FS_T_INTEGER, FS_T_MAP, FS_T_STRING, FsValue, fs_value_to_row_cell, parse_fs_fields, serialize_fs_value
from rowcell import CELL_T_LONG, CELL_T_STRING


def main() raises:
    var fields = parse_fs_fields('{"email":{"stringValue":"ada@example.com"},"visits":{"integerValue":"3"}}')
    assert_equal(fields.type_tag, FS_T_MAP)
    assert_true(fields.map_has(String("visits")))
    assert_false(fields.map_has(String("name")))
    assert_equal(fields.map_get(String("email")).type_tag, FS_T_STRING)
    assert_equal(fields.map_get(String("email")).as_string(), "ada@example.com")
    assert_equal(fields.map_get(String("visits")).type_tag, FS_T_INTEGER)

    var visits = fs_value_to_row_cell(fields.map_get(String("visits")))
    assert_equal(visits.type_tag, CELL_T_LONG)
    assert_equal(visits.as_long(), Int64(3))

    var huge = fs_value_to_row_cell(FsValue.integer(String("18446744073709551615")))
    assert_equal(huge.type_tag, CELL_T_STRING)
    assert_equal(huge.as_string(), "18446744073709551615")

    assert_equal(serialize_fs_value(FsValue.string(String("x"))), '{"stringValue":"x"}')
    assert_equal(serialize_fs_value(FsValue.boolean(True)), '{"booleanValue":true}')
```

A key-value store over Firestore. `put` is one Commit that replaces the whole
document, `get` one BatchGetDocuments, and a key that is not there reads as
`None`:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_firestore.firestore_value import FsValue
from gcp_firestore.document_store import FirestoreDocumentStore
from gcp_firestore.firestore_scripted import ScriptedFirestore
from http_core.transport.scripted import ScriptedConnector

comptime RT = BlockingRuntime[NoopSink]


def profile(var email: String, var visits: String) -> FsValue:
    var keys = List[String]()
    var values = List[FsValue]()
    keys.append(String("email"))
    values.append(FsValue.string(email^))
    keys.append(String("visits"))
    values.append(FsValue.integer(visits^))
    return FsValue.map_of(keys^, values^)


def document_store(mut script: ScriptedFirestore) raises -> FirestoreDocumentStore[ScriptedConnector]:
    return FirestoreDocumentStore[ScriptedConnector](
        script.take_connector(), String("demo-project"), String("(default)"), String("test-bearer")
    )


def main() raises:
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var script = ScriptedFirestore()
    script.queue_response(200, '{"writeResults":[{"updateTime":"2026-10-01T00:00:01Z"}]}')
    script.queue_response(
        200,
        '[{"found":{"name":"projects/demo-project/databases/(default)/documents/profiles/ada",'
        + '"fields":{"email":{"stringValue":"ada@example.com"},"visits":{"integerValue":"3"}}}}]',
    )
    script.queue_response(200, '[{"missing":"projects/demo-project/databases/(default)/documents/profiles/bob"}]')
    var store = document_store(script)

    store.put[RT](reactor, String("profiles"), String("ada"), profile(String("ada@example.com"), String("3")))
    var ada = store.get[RT](reactor, String("profiles"), String("ada"))
    assert_true(Bool(ada))
    assert_equal(ada.value().map_get(String("email")).as_string(), "ada@example.com")
    assert_false(Bool(store.get[RT](reactor, String("profiles"), String("bob"))))

    assert_equal(script.call_count(), 3)
    assert_equal(script.call_method(0), "POST")
    assert_equal(script.call_path(0), "/v1/projects/demo-project/databases/%28default%29/documents:commit")
    assert_true('"stringValue":"ada@example.com"' in script.call_body(0))
    assert_equal(script.call_path(1), "/v1/projects/demo-project/databases/%28default%29/documents:batchGet")
    assert_equal(script.call_bearer(1), "test-bearer")
```

A query returns each document's key (the last segment of its name) and its
fields; the structured query is read strictly before anything is sent:

```mojo module
from std.testing import assert_equal, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_firestore.document_store import FirestoreDocumentStore
from gcp_firestore.firestore_scripted import ScriptedFirestore
from http_core.transport.scripted import ScriptedConnector

comptime RT = BlockingRuntime[NoopSink]


def document_store(mut script: ScriptedFirestore) raises -> FirestoreDocumentStore[ScriptedConnector]:
    return FirestoreDocumentStore[ScriptedConnector](
        script.take_connector(), String("demo-project"), String("(default)"), String("test-bearer")
    )


def main() raises:
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var script = ScriptedFirestore()
    script.queue_response(
        200,
        '[{"document":{"name":"projects/demo-project/databases/(default)/documents/profiles/ada",'
        + '"fields":{"email":{"stringValue":"ada@example.com"}}},"readTime":"2026-10-01T00:00:01Z"},'
        + '{"document":{"name":"projects/demo-project/databases/(default)/documents/profiles/bob",'
        + '"fields":{"email":{"stringValue":"bob@example.com"}}},"readTime":"2026-10-01T00:00:01Z"}]',
    )
    var store = document_store(script)
    var entries = store.query[RT](reactor, String("profiles"), String('{"from":[{"collectionId":"profiles"}]}'))
    assert_equal(entries[0].key, "ada")
    assert_equal(entries[1].key, "bob")
    assert_equal(entries[1].fields.map_get(String("email")).as_string(), "bob@example.com")
    assert_equal(script.call_path(0), "/v1/projects/demo-project/databases/%28default%29/documents:runQuery")

    var refused = False
    try:
        _ = store.query[RT](reactor, String("profiles"), String('{"form":[{"collectionId":"profiles"}]}'))
    except:
        refused = True
    assert_true(refused)
    assert_equal(script.call_count(), 1)
```

A create that loses to an existing document raises the typed
already-exists error, which a caller tells apart from any other failure
without reading the message:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_firestore.firestore_value import FsValue
from gcp_firestore.firestore_scripted import ScriptedFirestore
from http_core.transport.scripted import ScriptedConnector
from gcp_firestore.firestore_client import FirestoreClient, is_already_exists_error, is_not_found_error

comptime RT = BlockingRuntime[NoopSink]


def profile(var email: String, var visits: String) -> FsValue:
    var keys = List[String]()
    var values = List[FsValue]()
    keys.append(String("email"))
    values.append(FsValue.string(email^))
    keys.append(String("visits"))
    values.append(FsValue.integer(visits^))
    return FsValue.map_of(keys^, values^)


def main() raises:
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var script = ScriptedFirestore()
    script.queue_response(
        409, '{"error":{"code":409,"status":"ALREADY_EXISTS","message":"Document already exists: ..."}}'
    )
    var client = FirestoreClient[ScriptedConnector](
        script.take_connector(), String("demo-project"), String("(default)"), String("test-bearer")
    )
    var failure = String()
    try:
        _ = client.create_document[RT](reactor, String("profiles"), String("ada"), profile(String("ada@example.com"), String("1")))
    except e:
        failure = String(e)
    assert_true(is_already_exists_error(failure))
    assert_false(is_not_found_error(failure))
    assert_equal(client.document_name(String("profiles"), String("ada")), "projects/demo-project/databases/(default)/documents/profiles/ada")
```

The objectstore conditional-write store takes the caller's reactor once, at
construction, because objectstore's verbs take none; every verb sends on it.
A create-if-absent put is one Commit with `currentDocument.exists = false`,
and the update time it answers is the object's etag:

```mojo module
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from objectstore.path import Path
from objectstore.types import WritePrecondition
from gcp_firestore.firestore_client import FirestoreClient
from gcp_firestore.firestore_conditional_store import FirestoreConditionalStore, document_text_to_bytes
from gcp_firestore.firestore_scripted import ScriptedFirestore
from http_core.transport.scripted import ScriptedConnector

comptime RT = BlockingRuntime[NoopSink]


def program_reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


def main() raises:
    var script = ScriptedFirestore()
    script.queue_response(200, '{"writeResults":[{"updateTime":"2026-10-01T00:00:01Z"}]}')
    var client = FirestoreClient[ScriptedConnector](
        script.take_connector(), String("demo-project"), String("(default)"), String("test-bearer")
    )
    var store = FirestoreConditionalStore[RT, ScriptedConnector](client^, program_reactor(), String("(default)"))
    var meta = store.conditional_put(
        Path.parse(String("items/a")), document_text_to_bytes(String("hello")), WritePrecondition.if_none_match_star()
    )
    assert_equal(meta.etag, "2026-10-01T00:00:01Z")
    assert_equal(script.call_path(0), "/v1/projects/demo-project/databases/%28default%29/documents:commit")
    assert_true('"exists":false' in script.call_body(0))
```

Where the client dials: an empty override is the public endpoint over TLS,
and `host:port` with `insecure` is an emulator over plain HTTP:

```mojo module
from std.testing import assert_equal, assert_true
from gcp_firestore.firestore_endpoint import FIRESTORE_HOST, FIRESTORE_PORT, parse_firestore_endpoint


def main() raises:
    var cloud = parse_firestore_endpoint(String(""), False)
    assert_equal(cloud.host, FIRESTORE_HOST)
    assert_equal(cloud.port, FIRESTORE_PORT)
    assert_true(cloud.is_https())

    var emulator = parse_firestore_endpoint(String("firestore-emulator:8080"), True)
    assert_equal(emulator.host, "firestore-emulator")
    assert_equal(emulator.port, UInt16(8080))
    assert_equal(emulator.scheme(), "http")
```
