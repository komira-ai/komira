# =============================================================================
# apns/tests/test_apns_outcome.mojo
# =============================================================================
#
# The outcome map: APNs's status and reason to ACCEPTED, DEAD or TRANSIENT.
#
#   test_2xx_is_accepted              200, and the ends of 2xx; 199 and 300
#                                     are not.
#   test_410_is_dead_for_any_reason   410 with `Unregistered`, `ExpiredToken`,
#                                     any other reason, no body and a body
#                                     that is not JSON.
#   test_400_bad_device_token_is_dead the one dead 400, with and without other
#                                     members around the reason.
#   test_every_other_answer_is_transient
#                                     every other 400 reason APNs documents,
#                                     the reason in another case or padded,
#                                     no reason, a reason that is not a
#                                     string, a body that is not an object;
#                                     `BadDeviceToken` under another status;
#                                     403, 404, 405, 413, 429, 500, 503, and
#                                     no status.
#   test_the_reason_is_read_from_a_bounded_body
#                                     `apns_reason` on a body of exactly
#                                     `APNS_MAX_ERROR_BODY_BYTES` (read) and
#                                     one byte more (not read), and what a
#                                     400 with each is.
# =============================================================================

from std.testing import assert_equal

from push_provider import DeliveryOutcome

from apns import APNS_MAX_ERROR_BODY_BYTES, apns_outcome, apns_reason


def _body(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(text.as_bytes()))
    return out^


def _reason_body(reason: String) -> List[UInt8]:
    return _body(String('{"reason":"') + reason + '"}')


def _name(status: Int, body: List[UInt8]) -> String:
    return apns_outcome(status, body).name()


def test_2xx_is_accepted() raises:
    assert_equal(_name(200, List[UInt8]()), "accepted")
    assert_equal(_name(200, _body("{}")), "accepted")
    assert_equal(_name(299, List[UInt8]()), "accepted")
    assert_equal(_name(199, List[UInt8]()), "transient")
    assert_equal(_name(300, List[UInt8]()), "transient")


def test_410_is_dead_for_any_reason() raises:
    assert_equal(
        _name(410, _body('{"reason":"Unregistered","timestamp":1790000000000}')),
        "dead",
    )
    assert_equal(_name(410, _reason_body("ExpiredToken")), "dead")
    assert_equal(_name(410, _reason_body("SomethingNew")), "dead")
    assert_equal(_name(410, List[UInt8]()), "dead")
    assert_equal(_name(410, _body("<html>gone</html>")), "dead")


def test_400_bad_device_token_is_dead() raises:
    assert_equal(_name(400, _reason_body("BadDeviceToken")), "dead")
    assert_equal(
        _name(400, _body('{"apns-id":"x","reason":"BadDeviceToken","more":[1]}')),
        "dead",
    )
    assert_equal(apns_outcome(400, _reason_body("BadDeviceToken")), DeliveryOutcome.dead())


def test_every_other_answer_is_transient() raises:
    for reason in [
        "BadCollapseId",
        "BadExpirationDate",
        "BadMessageId",
        "BadPriority",
        "BadTopic",
        "DeviceTokenNotForTopic",
        "DuplicateHeaders",
        "IdleTimeout",
        "InvalidPushType",
        "MissingDeviceToken",
        "MissingTopic",
        "PayloadEmpty",
        "TopicDisallowed",
        "baddevicetoken",
        "BADDEVICETOKEN",
        " BadDeviceToken",
        "BadDeviceToken ",
        "BadDeviceTokens",
        "",
    ]:
        assert_equal(_name(400, _reason_body(String(reason))), "transient", reason)
    assert_equal(_name(400, List[UInt8]()), "transient", "no body")
    assert_equal(_name(400, _body("BadDeviceToken")), "transient", "a bare word")
    assert_equal(_name(400, _body('["BadDeviceToken"]')), "transient", "an array")
    assert_equal(_name(400, _body('{"reason":7}')), "transient", "a number")
    assert_equal(_name(400, _body('{"why":"BadDeviceToken"}')), "transient", "another member")
    assert_equal(_name(400, _body('{"reason":"BadDeviceToken"')), "transient", "cut short")

    # BadDeviceToken is dead only on a 400.
    assert_equal(_name(403, _reason_body("BadDeviceToken")), "transient")
    assert_equal(_name(500, _reason_body("BadDeviceToken")), "transient")

    assert_equal(_name(403, _reason_body("ExpiredProviderToken")), "transient")
    assert_equal(_name(403, _reason_body("InvalidProviderToken")), "transient")
    assert_equal(_name(403, _reason_body("MissingProviderToken")), "transient")
    assert_equal(_name(404, _reason_body("BadPath")), "transient")
    assert_equal(_name(405, _reason_body("MethodNotAllowed")), "transient")
    assert_equal(_name(413, _reason_body("PayloadTooLarge")), "transient")
    assert_equal(_name(429, _reason_body("TooManyRequests")), "transient")
    assert_equal(_name(429, _reason_body("TooManyProviderTokenUpdates")), "transient")
    assert_equal(_name(500, _reason_body("InternalServerError")), "transient")
    assert_equal(_name(503, _reason_body("ServiceUnavailable")), "transient")
    assert_equal(_name(503, _reason_body("Shutdown")), "transient")
    assert_equal(_name(0, List[UInt8]()), "transient")


def _padded_reason_body(total: Int) -> List[UInt8]:
    """`{"reason":"BadDeviceToken","pad":"xx..."}`, `total` bytes long."""
    var head = String('{"reason":"BadDeviceToken","pad":"')
    var tail = String('"}')
    var out = _body(head)
    for _ in range(total - head.byte_length() - tail.byte_length()):
        out.append(UInt8(ord("x")))
    out.extend(Span(tail.as_bytes()))
    return out^


def test_the_reason_is_read_from_a_bounded_body() raises:
    assert_equal(apns_reason(_reason_body("Unregistered")), "Unregistered")
    assert_equal(apns_reason(List[UInt8]()), "")
    assert_equal(apns_reason(_body('{"reason":null}')), "")

    var at_cap = _padded_reason_body(APNS_MAX_ERROR_BODY_BYTES)
    assert_equal(len(at_cap), APNS_MAX_ERROR_BODY_BYTES)
    assert_equal(apns_reason(at_cap), "BadDeviceToken")
    assert_equal(_name(400, at_cap), "dead")

    var over_cap = _padded_reason_body(APNS_MAX_ERROR_BODY_BYTES + 1)
    assert_equal(len(over_cap), APNS_MAX_ERROR_BODY_BYTES + 1)
    assert_equal(apns_reason(over_cap), "")
    assert_equal(_name(400, over_cap), "transient")


def main() raises:
    test_2xx_is_accepted()
    print("PASS 2xx is accepted")
    test_410_is_dead_for_any_reason()
    print("PASS 410 is dead for any reason")
    test_400_bad_device_token_is_dead()
    print("PASS 400 BadDeviceToken is dead")
    test_every_other_answer_is_transient()
    print("PASS every other answer is transient")
    test_the_reason_is_read_from_a_bounded_body()
    print("PASS the reason is read from a bounded body")
