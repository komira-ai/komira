# =============================================================================
# test_firestore_from_work_stealing_task.mojo — the Firestore client and the
#   stores on it, called from a task on WorkStealingRuntime.
# =============================================================================
#
# A worker thread of WorkStealingRuntime drives a runtime, so a
# BlockingRuntime built on it raises NestedRuntimeError
# (async_rt/runtime/nested_runtime.mojo). Each task here makes Firestore
# calls on a worker, over a ScriptedFirestore (no socket), on a reactor its
# step passes in as the caller, with the runtime type
# `WorkStealingRuntime[_FirestoreTask]`, and must finish with the calls'
# answers:
#
#   (1) every FirestoreClient call: create_document, get_document,
#       patch_document, run_query, delete_document, create_if_absent and
#       update_if_unchanged;
#   (2) FirestoreDocumentStore's put, get (found and absent), delete and
#       query;
#   (3) FirestoreConditionalStore's conditional_put (create), get and head.
#
# Each task also reports whether its thread carried the "drives a runtime"
# mark, so a pass cannot come from a call that ran off the workers. The
# step's reactor is its own local value, built and dropped within the step:
# a task holds no `Reactor` between steps (StealableTask).
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import assert_equal

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.nested_runtime import thread_drives_runtime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingJoinHandle,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    StealableTask,
    TaskStep,
)
from http_core.transport.scripted import ScriptedConnector
from objectstore.path import Path
from objectstore.types import WritePrecondition

from gcp_firestore.document_store import FirestoreDocumentStore
from gcp_firestore.firestore_client import FirestoreClient
from gcp_firestore.firestore_conditional_store import (
    FirestoreConditionalStore,
    bytes_to_document_text,
    document_text_to_bytes,
)
from gcp_firestore.firestore_scripted import ScriptedFirestore
from gcp_firestore.firestore_value import FsValue


comptime _PROJECT: String = "example-project"
comptime _DATABASE: String = "(default)"
comptime _BEARER: String = "ya29.test-access-token"
comptime _DOCS: String = "projects/example-project/databases/(default)/documents/"

comptime _CLIENT: Int = 0
comptime _DOCUMENT_STORE: Int = 1
comptime _CONDITIONAL_STORE: Int = 2


def _commit_ok(t: String) -> String:
    return String('{"writeResults":[{"updateTime":"') + t + String('"}],"commitTime":"') + t + String('"}')


def _doc_json(collection: String, doc: String, field: String, value: String) -> String:
    return (
        String('{"name":"') + _DOCS + collection + String("/") + doc + String('",')
        + String('"fields":{"') + field + String('":{"stringValue":"') + value + String('"}},')
        + String('"createTime":"2026-10-01T00:00:00Z","updateTime":"2026-10-01T01:00:00Z"}')
    )


def _found(collection: String, doc: String, field: String, value: String) -> String:
    return String('[{"found":') + _doc_json(collection, doc, field, value) + String("}]")


def _one_field(var field: String, var value: String) -> FsValue:
    var keys = List[String]()
    var values = List[FsValue]()
    keys.append(field^)
    values.append(FsValue.string(value^))
    return FsValue.map_of(keys^, values^)


def _make_reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


def _client(mut script: ScriptedFirestore) raises -> FirestoreClient[ScriptedConnector]:
    return FirestoreClient[ScriptedConnector](
        script.take_connector(), String(_PROJECT), String(_DATABASE), String(_BEARER)
    )


def _client_calls[RT: Runtime](mut reactor: Reactor[RT.Sink]) raises -> String:
    """Every FirestoreClient call, in order; the answers joined by `|`."""
    var script = ScriptedFirestore()
    script.queue_response(200, _commit_ok(String("2026-10-01T02:00:00Z")))
    script.queue_response(200, _found(String("users"), String("ada"), String("email"), String("ada@example.com")))
    script.queue_response(200, _commit_ok(String("2026-10-01T03:00:00Z")))
    script.queue_response(
        200, String('[{"document":') + _doc_json(String("users"), String("ada"), String("email"), String("ada@example.com")) + String("}]")
    )
    script.queue_response(200, _found(String("users"), String("ada"), String("email"), String("ada@example.com")))
    script.queue_response(200, _commit_ok(String("2026-10-01T04:00:00Z")))
    script.queue_response(200, _commit_ok(String("2026-10-01T05:00:00Z")))
    script.queue_response(200, _commit_ok(String("2026-10-01T06:00:00Z")))
    var client = _client(script)
    var fields = _one_field(String("email"), String("ada@example.com"))
    var out = String()
    out += client.create_document[RT](reactor, String("users"), String("ada"), fields).update_time + String("|")
    out += client.get_document[RT](reactor, String("users"), String("ada")).get_field(String("email")).as_string() + String("|")
    out += client.patch_document[RT](reactor, String("users"), String("ada"), fields).update_time + String("|")
    out += String(len(client.run_query[RT](reactor, String('{"from":[{"collectionId":"users"}]}')))) + String("|")
    client.delete_document[RT](reactor, String("users"), String("ada"))
    out += String("deleted|")
    out += client.create_if_absent[RT](reactor, String("users"), String("bob"), fields).update_time + String("|")
    out += client.update_if_unchanged[RT](
        reactor, String("users"), String("bob"), fields, String("2026-10-01T05:00:00Z")
    ).update_time + String("|")
    out += String(script.call_count())
    return out^


def _document_store_calls[RT: Runtime](mut reactor: Reactor[RT.Sink]) raises -> String:
    """FirestoreDocumentStore's put, get (found, then absent), delete and
    query; the answers joined by `|`."""
    var script = ScriptedFirestore()
    script.queue_response(200, _commit_ok(String("2026-10-01T02:00:00Z")))
    script.queue_response(200, _found(String("profiles"), String("ada"), String("email"), String("ada@example.com")))
    script.queue_response(200, String('[{"missing":"') + _DOCS + String('profiles/bob"}]'))
    script.queue_response(200, _found(String("profiles"), String("ada"), String("email"), String("ada@example.com")))
    script.queue_response(200, _commit_ok(String("2026-10-01T03:00:00Z")))
    script.queue_response(
        200, String('[{"document":') + _doc_json(String("profiles"), String("ada"), String("email"), String("ada@example.com")) + String("}]")
    )
    var store = FirestoreDocumentStore[ScriptedConnector](
        script.take_connector(), String(_PROJECT), String(_DATABASE), String(_BEARER)
    )
    var out = String()
    store.put[RT](reactor, String("profiles"), String("ada"), _one_field(String("email"), String("ada@example.com")))
    out += store.get[RT](reactor, String("profiles"), String("ada")).value().map_get(String("email")).as_string() + String("|")
    out += String(Bool(store.get[RT](reactor, String("profiles"), String("bob")))) + String("|")
    store.delete[RT](reactor, String("profiles"), String("ada"))
    var entries = store.query[RT](reactor, String("profiles"), String('{"from":[{"collectionId":"profiles"}]}'))
    out += entries[0].key + String("|")
    out += String(script.call_count())
    return out^


def _conditional_store_calls[
    RT: Runtime
](var reactor: Reactor[RT.Sink]) raises -> String:
    """FirestoreConditionalStore's create-if-absent put, get and head, on a
    store that holds `reactor`; the answers joined by `|`."""
    var script = ScriptedFirestore()
    script.queue_response(200, _commit_ok(String("2026-10-01T02:00:00Z")))
    script.queue_response(200, _found(String("items"), String("a"), String("value"), String("hello")))
    script.queue_response(200, _found(String("items"), String("a"), String("value"), String("hello")))
    var store = FirestoreConditionalStore[RT, ScriptedConnector](
        _client(script), reactor^, String(_DATABASE)
    )
    var body = document_text_to_bytes(String("hello"))
    var out = String()
    out += store.conditional_put(
        Path.parse(String("items/a")), body, WritePrecondition.if_none_match_star()
    ).etag + String("|")
    out += bytes_to_document_text(store.get(Path.parse(String("items/a"))), String("items/a")) + String("|")
    out += store.head(Path.parse(String("items/a"))).etag + String("|")
    out += String(script.call_count())
    return out^


struct _FirestoreTask(StealableTask):
    """One step: the calls of `kind`, then whether the step's thread drives a
    runtime, joined by `|`."""

    comptime Output = String

    var kind: Int

    def __init__(out self, kind: Int):
        self.kind = kind

    def step(mut self, mut io: StepIo) -> TaskStep[String]:
        var marked = String(thread_drives_runtime())
        try:
            var answers: String
            if self.kind == _CLIENT:
                var reactor = _make_reactor()
                answers = _client_calls[_OnWorker](reactor)
            elif self.kind == _DOCUMENT_STORE:
                var reactor = _make_reactor()
                answers = _document_store_calls[_OnWorker](reactor)
            else:
                var reactor = _make_reactor()
                answers = _conditional_store_calls[_OnWorker](reactor^)
            return TaskStep[String].done(answers + String("|on a worker: ") + marked)
        except e:
            return TaskStep[String].error(String(e))


comptime _OnWorker = WorkStealingRuntime[_FirestoreTask]
"""The runtime the tasks run on, which they name as the calls' `RT`."""


def _runtime() raises -> WorkStealingRuntime[_FirestoreTask]:
    return WorkStealingRuntime[_FirestoreTask](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=4,
            worker_threads=Optional[Int](2),
        )
    )


def _run_on_a_worker(kind: Int) raises -> String:
    """Spawn one `_FirestoreTask` of `kind` and join it: its answers, or the
    message it failed with, after `ERR: `."""
    var rt = _runtime()
    var outcome = rt.spawn(_FirestoreTask(kind)).join()
    _ = rt^
    if outcome.kind() != OUTCOME_DONE:
        return String("ERR: ") + outcome.message()
    return outcome.take_value()


def test_every_client_call_finishes_on_a_work_stealing_worker() raises:
    """The seven client calls, made from a task on a worker, each give their
    answer, and the step ran on a marked worker thread."""
    assert_equal(
        _run_on_a_worker(_CLIENT),
        String(
            "2026-10-01T02:00:00Z|ada@example.com|2026-10-01T03:00:00Z|1|deleted|"
            "2026-10-01T05:00:00Z|2026-10-01T06:00:00Z|8|on a worker: True"
        ),
    )


def test_document_store_finishes_on_a_work_stealing_worker() raises:
    """The put, get, an absent get, delete and query of the document store, made
    from a task on a worker, each give their answer."""
    assert_equal(
        _run_on_a_worker(_DOCUMENT_STORE),
        String("ada@example.com|False|ada|6|on a worker: True"),
    )


def test_conditional_store_finishes_on_a_work_stealing_worker() raises:
    """A create-if-absent put, a get and a head of the conditional store, made
    from a task on a worker, each give their answer."""
    assert_equal(
        _run_on_a_worker(_CONDITIONAL_STORE),
        String("2026-10-01T02:00:00Z|hello|2026-10-01T01:00:00Z|3|on a worker: True"),
    )


def main() raises:
    test_every_client_call_finishes_on_a_work_stealing_worker()
    test_document_store_finishes_on_a_work_stealing_worker()
    test_conditional_store_finishes_on_a_work_stealing_worker()
    print("PASS gcp_firestore from a work-stealing task")
