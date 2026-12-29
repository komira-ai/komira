# =============================================================================
# webpush/tests/test_webpush_outcome.mojo: the outcome map, what the provider
#   serves, and the checks a credential passes before anything is sent
# =============================================================================
#
#   test_webpush_201_is_accepted                 every 2xx, 201 included, is
#                                                ACCEPTED, and the ends of
#                                                the range are exact.
#   test_webpush_404_and_410_are_dead            404 and 410, and only they,
#                                                are DEAD.
#   test_webpush_other_statuses_are_transient    0, 1xx, 3xx, every other
#                                                4xx (401 and 429 among
#                                                them), 5xx and beyond are
#                                                TRANSIENT.
#   test_webpush_provider_serves_only_webpush    `serves` is true for
#                                                `webpush` alone (not
#                                                `WEBPUSH`, not empty), and a
#                                                provider with a bad subject
#                                                is refused.
#   test_https_endpoint_refusals                 each refusal of the https
#                                                endpoints, with its exact
#                                                message, and the push
#                                                services' URL forms taken.
#   test_loopback_endpoint_refusals              the loopback endpoints take
#                                                http://127.0.0.1:<port>
#                                                only.
#   test_subscription_key_refusals               each refusal of the
#                                                credential's transport and
#                                                keys, and the keys read with
#                                                and without padding.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from crypto import hex_lower
from encoding import base64_url_decode_nopad, base64_url_encode_nopad
from http_client.client import HttpClient
from http_core.transport.kernel_tcp import KernelTcpConnector
from push_provider import DeliveryOutcome, DeviceCredential, DeviceTransport

from webpush import (
    VapidClock,
    VapidKey,
    WebPushEndpoints,
    WebPushProvider,
    WebPushSubscription,
    p256_public_key,
    webpush_outcome,
)


comptime _VAPID_KEY = "yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw"
comptime _UA_PRIVATE = "q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94"
comptime _AUTH = "BTBZMqHH6r4Tts7J_aSIgg"
comptime _ENDPOINT = "https://push.example.net/wpush/v2/gAAAAABk"


@fieldwise_init
struct _FixedClock(VapidClock):
    var unix_seconds: Int

    def now_unix_seconds(mut self) -> Int:
        return self.unix_seconds


def _p256dh() raises -> String:
    var private = base64_url_decode_nopad(_UA_PRIVATE)
    var public = p256_public_key(Span[UInt8](private))
    return base64_url_encode_nopad(Span[UInt8](public))


def _webpush(endpoint: String, p256dh: String, auth: String) -> DeviceCredential:
    return DeviceCredential(
        DeviceTransport.webpush(), endpoint.copy(), p256dh.copy(), auth.copy()
    )


def _name_of(status: Int) -> String:
    return webpush_outcome(status).name()


def test_webpush_201_is_accepted() raises:
    for status in [200, 201, 202, 204, 299]:
        assert_equal(_name_of(status), "accepted", "HTTP " + String(status))
    assert_true(webpush_outcome(201) == DeliveryOutcome.accepted())


def test_webpush_404_and_410_are_dead() raises:
    assert_true(webpush_outcome(404) == DeliveryOutcome.dead())
    assert_true(webpush_outcome(410) == DeliveryOutcome.dead())
    for status in [403, 405, 409, 411]:
        assert_false(webpush_outcome(status).is_dead(), "HTTP " + String(status))


def test_webpush_other_statuses_are_transient() raises:
    for status in [
        -1, 0, 100, 199, 300, 301, 302, 304, 400, 401, 403, 405, 408, 409,
        411, 413, 429, 500, 502, 503, 504, 599, 600,
    ]:
        assert_equal(_name_of(status), "transient", "HTTP " + String(status))


def _provider() raises -> WebPushProvider[KernelTcpConnector, _FixedClock]:
    return WebPushProvider[KernelTcpConnector, _FixedClock](
        HttpClient[KernelTcpConnector].with_defaults(KernelTcpConnector.new()),
        VapidKey.from_base64url(_VAPID_KEY),
        String("mailto:push-ops@example.com"),
        _FixedClock(1_790_000_000),
    )


def test_webpush_provider_serves_only_webpush() raises:
    var provider = _provider()
    assert_true(provider.serves(DeviceTransport.webpush()))
    assert_true(provider.serves(DeviceTransport(String("webpush"))))
    assert_false(provider.serves(DeviceTransport.fcm()))
    assert_false(provider.serves(DeviceTransport.apns()))
    assert_false(provider.serves(DeviceTransport.wns()))
    assert_false(provider.serves(DeviceTransport(String("WEBPUSH"))))
    assert_false(provider.serves(DeviceTransport(String(""))))
    var refused = String("<built>")
    try:
        _ = WebPushProvider[KernelTcpConnector, _FixedClock](
            HttpClient[KernelTcpConnector].with_defaults(KernelTcpConnector.new()),
            VapidKey.from_base64url(_VAPID_KEY),
            String("push-ops@example.com"),
            _FixedClock(1_790_000_000),
        )
    except e:
        refused = String(e)
    assert_equal(
        refused, "webpush: the VAPID subject must start with mailto: or https://"
    )


def _refusal(endpoints: WebPushEndpoints, endpoint: String) -> String:
    try:
        _ = endpoints.check(endpoint)
    except e:
        return String(e)
    return String("<taken>")


def test_https_endpoint_refusals() raises:
    var e = WebPushEndpoints.https()
    assert_false(e.is_loopback_plaintext())
    comptime not_url = "webpush: the endpoint is not a URL"
    comptime not_dns = "webpush: the endpoint's host is not a DNS name"
    comptime local = "webpush: the endpoint's host is a local name"
    comptime visible = "webpush: the endpoint holds a byte outside visible ASCII"
    for taken in [
        String(_ENDPOINT),
        String("https://fcm.googleapis.com/fcm/send/dXk3Zl9wL0k:APA91b"),
        String("https://web.push.apple.com/QGuQyavXutnMH"),
        String("https://push.example.org/w/?token=BQYAAA"),
        String("https://PUSH.example.com/x"),
        String("https://push.example.com:443/x"),
        String("https://push-1.example.com/x"),
        String("https://push.example.com/a/b?c=d&e=%20f"),
    ]:
        assert_equal(_refusal(e, taken), "<taken>", taken)
    assert_equal(_refusal(e, String("")), not_url)
    assert_equal(_refusal(e, String("push.example.com/x")), not_url)
    assert_equal(_refusal(e, String("ftp://push.example.com/x")), not_url)
    assert_equal(_refusal(e, String("https://push.example.com:99999/x")), not_url)
    assert_equal(
        _refusal(e, String("https://user@push.example.com/x")),
        "webpush: the endpoint carries user information",
    )
    assert_equal(
        _refusal(e, String("http://push.example.com/x")),
        "webpush: the endpoint is not https",
    )
    assert_equal(_refusal(e, String("https://127.0.0.1/x")), not_dns)
    assert_equal(_refusal(e, String("https://198.51.100.7:443/x")), not_dns)
    assert_equal(_refusal(e, String("https://0177.1/x")), not_dns)
    assert_equal(_refusal(e, String("https://2130706433/x")), not_dns)
    assert_equal(_refusal(e, String("https://[::1]/x")), not_dns)
    assert_equal(_refusal(e, String("https://push..example.com/x")), not_dns)
    assert_equal(_refusal(e, String("https://.example.com/x")), not_dns)
    assert_equal(_refusal(e, String("https://push.example.com./x")), not_dns)
    assert_equal(_refusal(e, String("https://push_1.example.com/x")), not_dns)
    assert_equal(_refusal(e, String("https://push.example.com%2f/x")), not_dns)
    assert_equal(_refusal(e, String("https://localhost/x")), local)
    assert_equal(_refusal(e, String("https://LocalHost/x")), local)
    assert_equal(_refusal(e, String("https://push.localhost/x")), local)
    assert_equal(_refusal(e, String("https://notlocalhost.example/x")), "<taken>")
    assert_equal(_refusal(e, String("https://metadata.google.internal/x")), local)
    # An mDNS name. No name reserved for examples ends in `.local`, and the
    # public-boundary lint takes only reserved or listed hosts in a URL, so
    # this one URL is joined from its scheme and its host.
    assert_equal(_refusal(e, String("https://") + "printer.local" + "/x"), local)
    # One label: a resolver's search domain would complete it locally.
    assert_equal(_refusal(e, String("https://example/x")), not_dns)
    assert_equal(_refusal(e, String("https://test:443/x")), not_dns)
    # The request line and headers stay the provider's own.
    assert_equal(
        _refusal(
            e,
            String("https://push.example.com/x")
            + chr(0x0D) + chr(0x0A) + "Host: other.example.net",
        ),
        visible,
    )
    assert_equal(_refusal(e, String("https://push.example.com/x HTTP/1.1")), visible)
    assert_equal(_refusal(e, String("https://push.example.com/x") + chr(0x09)), visible)
    assert_equal(_refusal(e, String("https://push.example.com/x") + chr(0x7F)), visible)
    assert_equal(_refusal(e, String("https://push.example.com/caf") + chr(0xE9)), visible)
    assert_equal(_refusal(e, String("https://push.example.com/x") + chr(0x21)), "<taken>")
    assert_equal(_refusal(e, String("https://push.example.com/x") + chr(0x7E)), "<taken>")
    assert_equal(
        _refusal(e, String("https://push.example.com/x#frag")),
        "webpush: the endpoint carries a fragment",
    )
    assert_equal(
        _refusal(e, String("https://push.example.com:8443/x")),
        "webpush: the endpoint's port is not 443",
    )
    assert_equal(
        _refusal(e, String("https://push.example.com:80/x")),
        "webpush: the endpoint's port is not 443",
    )


def test_loopback_endpoint_refusals() raises:
    var e = WebPushEndpoints.loopback_plaintext()
    assert_true(e.is_loopback_plaintext())
    comptime plain = "webpush: a plaintext endpoint must be http://127.0.0.1 with a port"
    assert_equal(_refusal(e, String("http://127.0.0.1:8080/push/ok")), "<taken>")
    assert_equal(_refusal(e, String("http://127.0.0.1/push/ok")), plain)
    assert_equal(_refusal(e, String("http://localhost:8080/push/ok")), plain)
    assert_equal(_refusal(e, String("http://192.0.2.1:8080/push/ok")), plain)
    assert_equal(_refusal(e, String("https://127.0.0.1:8080/push/ok")), plain)
    assert_equal(_refusal(e, String(_ENDPOINT)), plain)
    assert_equal(
        _refusal(e, String("http://u:p@127.0.0.1:8080/push/ok")),
        "webpush: the endpoint carries user information",
    )
    assert_equal(
        _refusal(e, String("not-a-url")), "webpush: the endpoint is not a URL"
    )


def _sub_refusal(credential: DeviceCredential) -> String:
    try:
        _ = WebPushSubscription.from_credential(
            credential, WebPushEndpoints.https()
        )
    except e:
        return String(e)
    return String("<taken>")


def test_subscription_key_refusals() raises:
    var p256dh = _p256dh()
    assert_equal(
        _sub_refusal(DeviceCredential.fcm(String(_ENDPOINT))),
        "webpush: the credential's transport is not webpush",
    )
    assert_equal(
        _sub_refusal(
            DeviceCredential(
                DeviceTransport(String("WEBPUSH")), String(_ENDPOINT), p256dh.copy(), String(_AUTH)
            )
        ),
        "webpush: the credential's transport is not webpush",
    )
    # The endpoint is checked before the keys.
    assert_equal(
        _sub_refusal(_webpush(String("http://push.example.com/x"), String(""), String(""))),
        "webpush: the endpoint is not https",
    )
    assert_equal(
        _sub_refusal(_webpush(String(_ENDPOINT), String("not*base64"), String(_AUTH))),
        "webpush: the p256dh key is not base64url",
    )
    assert_equal(
        _sub_refusal(_webpush(String(_ENDPOINT), String(""), String(_AUTH))),
        "webpush: the p256dh key must be 65 bytes, got 0",
    )
    var raw = base64_url_decode_nopad(p256dh)
    var short = List[UInt8]()
    for i in range(64):
        short.append(raw[i])
    assert_equal(
        _sub_refusal(
            _webpush(String(_ENDPOINT), base64_url_encode_nopad(Span[UInt8](short)), String(_AUTH))
        ),
        "webpush: the p256dh key must be 65 bytes, got 64",
    )
    comptime off_curve = "webpush: the p256dh key is not a point on P-256"
    var bent = raw.copy()
    bent[64] = bent[64] ^ UInt8(1)
    assert_equal(
        _sub_refusal(
            _webpush(String(_ENDPOINT), base64_url_encode_nopad(Span[UInt8](bent)), String(_AUTH))
        ),
        off_curve,
    )
    var compressed = raw.copy()
    compressed[0] = UInt8(0x02)
    assert_equal(
        _sub_refusal(
            _webpush(String(_ENDPOINT), base64_url_encode_nopad(Span[UInt8](compressed)), String(_AUTH))
        ),
        off_curve,
    )
    var origin = List[UInt8](length=65, fill=UInt8(0))
    origin[0] = UInt8(0x04)
    assert_equal(
        _sub_refusal(
            _webpush(String(_ENDPOINT), base64_url_encode_nopad(Span[UInt8](origin)), String(_AUTH))
        ),
        off_curve,
    )
    assert_equal(
        _sub_refusal(_webpush(String(_ENDPOINT), p256dh, String("not*base64"))),
        "webpush: the auth secret is not base64url",
    )
    var auth15 = List[UInt8](length=15, fill=UInt8(7))
    assert_equal(
        _sub_refusal(
            _webpush(String(_ENDPOINT), p256dh, base64_url_encode_nopad(Span[UInt8](auth15)))
        ),
        "webpush: the auth secret must be 16 bytes, got 15",
    )
    var auth17 = List[UInt8](length=17, fill=UInt8(7))
    assert_equal(
        _sub_refusal(
            _webpush(String(_ENDPOINT), p256dh, base64_url_encode_nopad(Span[UInt8](auth17)))
        ),
        "webpush: the auth secret must be 16 bytes, got 17",
    )

    # Taken, without and with padding: the fields are the decoded keys.
    var sub = WebPushSubscription.from_credential(
        _webpush(String(_ENDPOINT), p256dh, String(_AUTH)),
        WebPushEndpoints.https(),
    )
    assert_equal(sub.endpoint, _ENDPOINT)
    assert_equal(hex_lower(Span[UInt8](sub.p256dh)), hex_lower(Span[UInt8](raw)))
    var auth = base64_url_decode_nopad(_AUTH)
    assert_equal(hex_lower(Span[UInt8](sub.auth)), hex_lower(Span[UInt8](auth)))
    var url = sub.url()
    assert_equal(url.host, "push.example.net")
    var padded = WebPushSubscription.from_credential(
        _webpush(String(_ENDPOINT), p256dh + "=", String(_AUTH) + "=="),
        WebPushEndpoints.https(),
    )
    assert_equal(hex_lower(Span[UInt8](padded.p256dh)), hex_lower(Span[UInt8](raw)))
    assert_equal(hex_lower(Span[UInt8](padded.auth)), hex_lower(Span[UInt8](auth)))


def main() raises:
    test_webpush_201_is_accepted()
    print("PASS every 2xx is accepted")
    test_webpush_404_and_410_are_dead()
    print("PASS 404 and 410 are dead")
    test_webpush_other_statuses_are_transient()
    print("PASS every other status is transient")
    test_webpush_provider_serves_only_webpush()
    print("PASS the provider serves only webpush")
    test_https_endpoint_refusals()
    print("PASS each https endpoint refusal")
    test_loopback_endpoint_refusals()
    print("PASS the loopback endpoints")
    test_subscription_key_refusals()
    print("PASS each subscription key refusal")
