# =============================================================================
# wns/tests/test_wns_outcome.mojo -- the outcome map, the channel URIs a wake
#   may go to, and the request a wake is.
# =============================================================================
#
# What each test proves:
#   * test_wns_outcome_map: every status maps to exactly one outcome: 200 to
#     299 ACCEPTED (both ends, and 199 and 300 past them are not), 410 DEAD,
#     and every other status WNS documents (400, 401, 403, 404, 405, 406,
#     413, 500, 503), 429 and 0 (no answer) TRANSIENT.
#   * test_wns_410_gone_is_the_only_dead_signal: 410 is DEAD, and no status
#     from 0 to 999 but 410 is: a 404 or a 401 never removes a device.
#   * test_wns_channel_refusals: URIs WNS issues pass (two host shapes, a
#     path, a query with escapes, an upper-case host); each refused URI
#     gives its exact reason: another scheme or spelling, no host, a host
#     off `.notify.windows.com` (the bare suffix, a host that only ends in
#     its letters, the suffix followed by another domain, userinfo naming
#     the suffix before another host, a port), a byte in the host outside a
#     DNS name, an empty label, a fragment, a space or a control byte.
#   * test_wns_raw_request_carries_only_id_and_kind: the body is exactly
#     `{"id":..,"kind":..}` (the keys read back are exactly those two, in
#     that order), a value that tries to add a `title` member stays inside
#     its string, empty values are kept; the channel URI and the token are
#     carried as given.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from json import parse_json_value
from push_provider import DeliveryOutcome

from wns import (
    WNS_CHANNEL_HOST_SUFFIX,
    WNS_STATUS_GONE,
    wns_channel_refusal,
    wns_outcome,
    wns_raw_request,
)


def _exactly_one(o: DeliveryOutcome) -> Bool:
    var n = 0
    if o.is_accepted():
        n += 1
    if o.is_dead():
        n += 1
    if o.is_transient():
        n += 1
    return n == 1


def test_wns_outcome_map() raises:
    for status in [200, 201, 204, 299]:
        assert_equal(wns_outcome(status).name(), "accepted", String(status))
    assert_equal(wns_outcome(410).name(), "dead")
    for status in [0, 199, 300, 400, 401, 403, 404, 405, 406, 413, 429, 500, 503]:
        assert_equal(wns_outcome(status).name(), "transient", String(status))
    for status in range(0, 1000):
        assert_true(_exactly_one(wns_outcome(status)), String(status))
    print("  test_wns_outcome_map PASS")


def test_wns_410_gone_is_the_only_dead_signal() raises:
    assert_equal(WNS_STATUS_GONE, 410)
    assert_true(wns_outcome(WNS_STATUS_GONE).is_dead())
    for status in range(0, 1000):
        if status != 410:
            assert_false(wns_outcome(status).is_dead(), String(status))
    print("  test_wns_410_gone_is_the_only_dead_signal PASS")


def _refused_as(uri: String, reason: String) raises:
    assert_equal(wns_channel_refusal(uri), reason, uri)


def test_wns_channel_refusals() raises:
    assert_equal(WNS_CHANNEL_HOST_SUFFIX, ".notify.windows.com")
    var ok = List[String]()
    ok.append("https://db5.notify.windows.com/?token=AwYAAAB%2BzWx%3D")
    ok.append("https://wns2-by3p.notify.windows.com/w/?token=BQYAAAA")
    ok.append("https://a.notify.windows.com")
    ok.append("https://a.b.notify.windows.com/")
    ok.append("https://DB5.Notify.Windows.COM/?token=x")
    for i in range(len(ok)):
        assert_equal(wns_channel_refusal(ok[i]), "", ok[i])

    _refused_as("http://db5.notify.windows.com/?token=x", "is not an https URL")
    _refused_as("HTTPS://db5.notify.windows.com/?token=x", "is not an https URL")
    _refused_as("https:/db5.notify.windows.com/", "is not an https URL")
    _refused_as("https:/", "is not an https URL")
    _refused_as("", "is not an https URL")
    _refused_as("https://", "has no host")
    _refused_as("https:///?token=x", "has no host")
    _refused_as("https://?token=x", "has no host")
    _refused_as("https://notify.windows.com/?token=x", "is not on notify.windows.com")
    _refused_as("https://.notify.windows.com/?token=x", "has a host with an empty label")
    _refused_as("https://evilnotify.windows.com/?token=x", "is not on notify.windows.com")
    _refused_as("https://db5.notify.windows.com.evil.example/?token=x", "is not on notify.windows.com")
    _refused_as("https://db5.notify.windows.example/?token=x", "is not on notify.windows.com")
    _refused_as("https://evil.example/?token=x", "is not on notify.windows.com")
    _refused_as("https://db5.notify.windows.com@evil.example/", "has a host that is not a DNS name")
    _refused_as("https://db5.notify.windows.com:8443/?token=x", "has a host that is not a DNS name")
    _refused_as("https://db5.notify.windows.com%2Fevil.example/", "has a host that is not a DNS name")
    _refused_as("https://db5_x.notify.windows.com/", "has a host that is not a DNS name")
    _refused_as("https://db5..notify.windows.com/", "has a host with an empty label")
    _refused_as("https://db5.notify.windows.com./", "has a host with an empty label")
    _refused_as("https://db5.notify.windows.com/#frag", "has a fragment")
    _refused_as("https://db5.notify.windows.com/?token=a b", "holds a byte that is not printable ASCII")
    _refused_as("https://db5.notify.windows.com/\n", "holds a byte that is not printable ASCII")
    _refused_as("https://db5.notify.windows.com/\x7f", "holds a byte that is not printable ASCII")
    _refused_as("https://db5.notify.windows.com/é", "holds a byte that is not printable ASCII")
    print("  test_wns_channel_refusals PASS")


def test_wns_raw_request_carries_only_id_and_kind() raises:
    var r = wns_raw_request(
        "https://db5.notify.windows.com/?token=t1", "tok-1", "evt-0001", "job.failed"
    )
    assert_equal(r.channel_uri, "https://db5.notify.windows.com/?token=t1")
    assert_equal(r.access_token, "tok-1")
    assert_equal(r.body, '{"id":"evt-0001","kind":"job.failed"}')
    var doc = parse_json_value(r.body)
    assert_equal(doc.num_members(), 2)
    assert_equal(doc.key_at(0), "id")
    assert_equal(doc.key_at(1), "kind")

    var hostile = wns_raw_request("u", "t", 'a"b\\c', 'k","title":"x')
    assert_equal(hostile.body, '{"id":"a\\"b\\\\c","kind":"k\\",\\"title\\":\\"x"}')
    var back = parse_json_value(hostile.body)
    assert_equal(back.num_members(), 2)
    assert_false(back.has("title"))
    var empty = wns_raw_request("u", "t", "", "")
    assert_equal(empty.body, '{"id":"","kind":""}')
    print("  test_wns_raw_request_carries_only_id_and_kind PASS")


def main() raises:
    test_wns_outcome_map()
    test_wns_410_gone_is_the_only_dead_signal()
    test_wns_channel_refusals()
    test_wns_raw_request_carries_only_id_and_kind()
    print("PASS wns outcome")
