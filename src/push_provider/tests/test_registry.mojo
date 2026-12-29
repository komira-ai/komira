# =============================================================================
# push_provider/tests/test_registry.mojo
# =============================================================================
#
# The registry and its fan-out, over fake providers that send nothing:
#
#   _Recorder serves one transport, answers one fixed outcome, and appends
#     "<label> <token> <wire>" to a log the test reads, where the wire is
#     `wake_data(id, kind)` serialized: what a provider whose transport
#     carries a payload would send.
#   _NoToken serves `fcm` and raises from every send, as a provider that
#     cannot get its own access token does.
#
# Routing: a credential goes to the first provider that serves its
# transport, and one that no provider serves is DEAD with no provider called
# and nothing raised. The fan-out: one outcome per credential in order,
# counts that balance, an empty list answering sent = 0, dead credentials
# named by position, only `id` and `kind` reaching a provider, and a raising
# provider stopping the fan-out with its own error. The seam's reactor: every
# send runs on the reactor the caller passed (_IdTaker takes an op id from it).
# =============================================================================

from std.memory import ArcPointer
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from json import parse_json_value
from push_provider import (
    DeliveryOutcome,
    DeviceCredential,
    DeviceTransport,
    NotifyResponse,
    PushDeliveryProvider,
    ProviderRegistry,
    wake_data,
)


comptime _RT = BlockingRuntime[NoopSink]
comptime _ID = "notif-42"
comptime _KIND = "mail_received"
comptime _WIRE = '{"id":"notif-42","kind":"mail_received"}'
comptime _NO_TOKEN = "fake: no access token; nothing was sent"


struct _Recorder(Movable, PushDeliveryProvider):
    var _label: String
    var _transport: DeviceTransport
    var _answer: DeliveryOutcome
    var _log: ArcPointer[List[String]]

    def __init__(
        out self,
        label: String,
        transport: DeviceTransport,
        answer: DeliveryOutcome,
        log: ArcPointer[List[String]],
    ):
        self._label = label.copy()
        self._transport = transport.copy()
        self._answer = answer
        self._log = log.copy()

    def serves(self, transport: DeviceTransport) -> Bool:
        return transport == self._transport

    def send_one[
        RT: Runtime
    ](
        mut self,
        credential: DeviceCredential,
        id: String,
        kind: String,
        mut reactor: Reactor[RT.Sink],
    ) raises -> DeliveryOutcome:
        self._log[].append(
            self._label
            + " "
            + credential.token
            + " "
            + wake_data(id, kind).serialize()
        )
        return self._answer


struct _NoToken(Movable, PushDeliveryProvider):
    def __init__(out self):
        pass

    def serves(self, transport: DeviceTransport) -> Bool:
        return transport == DeviceTransport.fcm()

    def send_one[
        RT: Runtime
    ](
        mut self,
        credential: DeviceCredential,
        id: String,
        kind: String,
        mut reactor: Reactor[RT.Sink],
    ) raises -> DeliveryOutcome:
        raise Error(_NO_TOKEN)


struct _IdTaker(Movable, PushDeliveryProvider):
    """Serves `fcm` and takes one op id from the reactor it is handed."""

    var _ids: ArcPointer[List[Int64]]

    def __init__(out self, ids: ArcPointer[List[Int64]]):
        self._ids = ids.copy()

    def serves(self, transport: DeviceTransport) -> Bool:
        return transport == DeviceTransport.fcm()

    def send_one[
        RT: Runtime
    ](
        mut self,
        credential: DeviceCredential,
        id: String,
        kind: String,
        mut reactor: Reactor[RT.Sink],
    ) raises -> DeliveryOutcome:
        self._ids[].append(reactor.alloc_op_id())
        return DeliveryOutcome.accepted()


def _new_log() -> ArcPointer[List[String]]:
    return ArcPointer[List[String]](List[String]())


def _credential(transport: String, token: String) -> DeviceCredential:
    return DeviceCredential(
        DeviceTransport(transport), token.copy(), String(""), String("")
    )


def test_registry_routes_fcm_credential_to_fcm_provider() raises:
    """An `fcm` credential goes to the provider serving `fcm`, not to the
    one before it serving `apns`, and its outcome is that provider's."""
    var log = _new_log()
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var registry = ProviderRegistry[_Recorder, _Recorder](
        _Recorder("apns", DeviceTransport.apns(), DeliveryOutcome.dead(), log),
        _Recorder("fcm", DeviceTransport.fcm(), DeliveryOutcome.accepted(), log),
    )
    var outcome = registry.send_via[_RT](
        DeviceCredential.fcm(String("tok-route")), _ID, _KIND, reactor
    )
    assert_equal(outcome, DeliveryOutcome.accepted())
    assert_equal(len(log[]), 1)
    assert_equal(log[][0], "fcm tok-route " + _WIRE)

    var apns = registry.send_via[_RT](
        _credential("apns", "apns-tok"), _ID, _KIND, reactor
    )
    assert_equal(apns, DeliveryOutcome.dead())
    assert_equal(len(log[]), 2)
    assert_equal(log[][1], "apns apns-tok " + _WIRE)


def test_registry_first_serving_provider_wins() raises:
    """With two providers serving `fcm`, the first one sends and the second
    is never called."""
    var log = _new_log()
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var registry = ProviderRegistry[_Recorder, _Recorder](
        _Recorder("first", DeviceTransport.fcm(), DeliveryOutcome.transient(), log),
        _Recorder("second", DeviceTransport.fcm(), DeliveryOutcome.accepted(), log),
    )
    var outcome = registry.send_via[_RT](
        DeviceCredential.fcm(String("t1")), _ID, _KIND, reactor
    )
    assert_equal(outcome, DeliveryOutcome.transient())
    assert_equal(len(log[]), 1)
    assert_equal(log[][0], "first t1 " + _WIRE)


def test_registry_reports_unserved_transport_as_dead_not_crash() raises:
    """A credential whose transport no provider serves is DEAD: no provider
    is called and nothing raises. That holds for a known transport with no
    provider (`apns`), an unknown name, a name differing only in case, and
    an empty name."""
    var log = _new_log()
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var registry = ProviderRegistry[_Recorder](
        _Recorder("fcm", DeviceTransport.fcm(), DeliveryOutcome.accepted(), log)
    )
    var names = List[String]()
    names.append(String("apns"))
    names.append(String("carrier-pigeon"))
    names.append(String("FCM"))
    names.append(String(""))
    for i in range(len(names)):
        var outcome = registry.send_via[_RT](
            _credential(names[i], "tok-" + String(i)), _ID, _KIND, reactor
        )
        assert_equal(outcome, DeliveryOutcome.dead(), names[i])
    assert_equal(len(log[]), 0)

    var creds = List[DeviceCredential]()
    creds.append(_credential("apns", "a1"))
    creds.append(DeviceCredential.fcm(String("f1")))
    var response = registry.notify[_RT](creds, _ID, _KIND, reactor)
    assert_equal(response.sent(), 2)
    assert_equal(response.dead(), 1)
    assert_equal(response.accepted(), 1)
    var dead = response.dead_positions()
    assert_equal(len(dead), 1)
    assert_equal(dead[0], 0)
    assert_equal(len(log[]), 1)
    assert_equal(log[][0], "fcm f1 " + _WIRE)


def test_notify_response_ledger_balances() raises:
    """A fan-out over every outcome: accepted + dead + transient = sent,
    each credential tried once in order, and the dead ones (one refused by
    its provider, one unserved) named by position."""
    var log = _new_log()
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var registry = ProviderRegistry[_Recorder, _Recorder, _Recorder](
        _Recorder("fcm", DeviceTransport.fcm(), DeliveryOutcome.accepted(), log),
        _Recorder("apns", DeviceTransport.apns(), DeliveryOutcome.dead(), log),
        _Recorder(
            "webpush", DeviceTransport.webpush(), DeliveryOutcome.transient(), log
        ),
    )
    var creds = List[DeviceCredential]()
    creds.append(DeviceCredential.fcm(String("f1")))
    creds.append(_credential("apns", "a1"))
    creds.append(_credential("webpush", "w1"))
    creds.append(_credential("wns", "n1"))
    creds.append(DeviceCredential.fcm(String("f2")))
    var response = registry.notify[_RT](creds, _ID, _KIND, reactor)

    assert_equal(response.sent(), 5)
    assert_equal(response.accepted(), 2)
    assert_equal(response.dead(), 2)
    assert_equal(response.transient(), 1)
    assert_equal(
        response.accepted() + response.dead() + response.transient(),
        response.sent(),
    )
    var dead = response.dead_positions()
    assert_equal(len(dead), 2)
    assert_equal(dead[0], 1)
    assert_equal(dead[1], 3)

    assert_equal(len(log[]), 4)
    assert_equal(log[][0], "fcm f1 " + _WIRE)
    assert_equal(log[][1], "apns a1 " + _WIRE)
    assert_equal(log[][2], "webpush w1 " + _WIRE)
    assert_equal(log[][3], "fcm f2 " + _WIRE)

    # The counts are read from the outcomes, whatever their order.
    var outcomes = List[DeliveryOutcome]()
    outcomes.append(DeliveryOutcome.transient())
    outcomes.append(DeliveryOutcome.dead())
    outcomes.append(DeliveryOutcome.transient())
    outcomes.append(DeliveryOutcome.accepted())
    var direct = NotifyResponse(outcomes^)
    assert_equal(direct.sent(), 4)
    assert_equal(direct.accepted(), 1)
    assert_equal(direct.dead(), 1)
    assert_equal(direct.transient(), 2)
    var direct_dead = direct.dead_positions()
    assert_equal(len(direct_dead), 1)
    assert_equal(direct_dead[0], 1)


def test_notify_response_zero_sent_is_a_distinguishable_world() raises:
    """No credential given: no provider is called and every count is 0,
    sent included. One credential tried and transiently refused also has no
    accepted and no dead, but its sent is 1, so the two never read alike."""
    var log = _new_log()
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var registry = ProviderRegistry[_Recorder](
        _Recorder(
            "fcm", DeviceTransport.fcm(), DeliveryOutcome.transient(), log
        )
    )
    var nothing = registry.notify[_RT](
        List[DeviceCredential](), _ID, _KIND, reactor
    )
    assert_equal(nothing.sent(), 0)
    assert_equal(nothing.accepted(), 0)
    assert_equal(nothing.dead(), 0)
    assert_equal(nothing.transient(), 0)
    assert_equal(len(nothing.dead_positions()), 0)
    assert_equal(len(log[]), 0)

    var one = List[DeviceCredential]()
    one.append(DeviceCredential.fcm(String("f1")))
    var refused = registry.notify[_RT](one, _ID, _KIND, reactor)
    assert_equal(refused.accepted(), nothing.accepted())
    assert_equal(refused.dead(), nothing.dead())
    assert_equal(refused.transient(), 1)
    assert_equal(refused.sent(), 1)
    assert_true(refused.sent() != nothing.sent())
    assert_equal(len(log[]), 1)


def test_content_blind_only_id_and_kind_reach_the_wire() raises:
    """The seam takes a credential, an id and a kind and nothing else, so a
    fan-out hands each provider exactly the id and kind given; the wake a
    provider sends from them has exactly the keys `id` and `kind`."""
    var log = _new_log()
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var registry = ProviderRegistry[_Recorder](
        _Recorder("fcm", DeviceTransport.fcm(), DeliveryOutcome.accepted(), log)
    )
    var creds = List[DeviceCredential]()
    creds.append(DeviceCredential.fcm(String("cred-1")))
    creds.append(DeviceCredential.fcm(String("cred-2")))
    var response = registry.notify[_RT](creds, _ID, _KIND, reactor)
    assert_equal(response.accepted(), 2)
    assert_equal(len(log[]), 2)
    assert_equal(log[][0], "fcm cred-1 " + _WIRE)
    assert_equal(log[][1], "fcm cred-2 " + _WIRE)

    var wire = parse_json_value(String(_WIRE))
    assert_true(wire.is_object())
    assert_equal(wire.num_members(), 2)
    assert_equal(wire.key_at(0), "id")
    assert_equal(wire.key_at(1), "kind")
    assert_equal(wire.get("id").as_string(), _ID)
    assert_equal(wire.get("kind").as_string(), _KIND)
    assert_false(wire.has("title"))
    assert_false(wire.has("body"))


def test_notify_stops_at_a_provider_that_raises() raises:
    """A provider that raises (no access token) stops the fan-out: `notify`
    raises its error unchanged, the credential before it was sent, and the
    one after it is never tried."""
    var log = _new_log()
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var registry = ProviderRegistry[_Recorder, _NoToken](
        _Recorder(
            "apns", DeviceTransport.apns(), DeliveryOutcome.accepted(), log
        ),
        _NoToken(),
    )
    var creds = List[DeviceCredential]()
    creds.append(_credential("apns", "a1"))
    creds.append(DeviceCredential.fcm(String("f1")))
    creds.append(_credential("apns", "a2"))
    var message = String()
    try:
        _ = registry.notify[_RT](creds, _ID, _KIND, reactor)
    except e:
        message = String(e)
    assert_equal(message, _NO_TOKEN)
    assert_equal(len(log[]), 1)
    assert_equal(log[][0], "apns a1 " + _WIRE)

    var direct = String()
    try:
        _ = registry.send_via[_RT](
            DeviceCredential.fcm(String("f2")), _ID, _KIND, reactor
        )
    except e:
        direct = String(e)
    assert_equal(direct, _NO_TOKEN)


def test_registry_hands_each_provider_the_callers_reactor() raises:
    """A fan-out runs each provider on the reactor the caller passed: two
    providers each take an op id, and the caller's own next id follows them
    in order, so none of them used a reactor of its own."""
    var ids = ArcPointer[List[Int64]](List[Int64]())
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var registry = ProviderRegistry[_IdTaker, _IdTaker](
        _IdTaker(ids), _IdTaker(ids)
    )
    var creds = List[DeviceCredential]()
    creds.append(DeviceCredential.fcm(String("r1")))
    creds.append(DeviceCredential.fcm(String("r2")))
    var response = registry.notify[_RT](creds, _ID, _KIND, reactor)
    assert_equal(response.accepted(), 2)
    var after = reactor.alloc_op_id()
    assert_equal(len(ids[]), 2)
    assert_equal(ids[][1], ids[][0] + 1)
    assert_equal(after, ids[][0] + 2)


def main() raises:
    test_registry_routes_fcm_credential_to_fcm_provider()
    print("PASS an fcm credential routes to the fcm provider")
    test_registry_first_serving_provider_wins()
    print("PASS the first serving provider sends")
    test_registry_reports_unserved_transport_as_dead_not_crash()
    print("PASS an unserved transport is dead, not a crash")
    test_notify_response_ledger_balances()
    print("PASS accepted + dead + transient = sent")
    test_notify_response_zero_sent_is_a_distinguishable_world()
    print("PASS sent = 0 is its own answer")
    test_content_blind_only_id_and_kind_reach_the_wire()
    print("PASS only id and kind reach the wire")
    test_notify_stops_at_a_provider_that_raises()
    print("PASS a raising provider stops the fan-out with its error")
    test_registry_hands_each_provider_the_callers_reactor()
    print("PASS each provider runs on the caller's reactor")
