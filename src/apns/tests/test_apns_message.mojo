# =============================================================================
# apns/tests/test_apns_message.mojo
# =============================================================================
#
# What one wake sends, apart from the socket.
#
#   test_the_wake_is_an_alert_push_with_fixed_words
#       the payload byte for byte, the constants of the push (type alert,
#       priority 10, the fixed alert body, one hour to expiry, the hosts and
#       the port).
#   test_content_blind_only_id_and_kind_besides_the_fixed_alert
#       the payload's members are exactly `id`, `kind` and `aps`; `id` and
#       `kind` are push_provider's `wake_data`, escaped, empty values kept;
#       `aps` is exactly the fixed alert and `mutable-content`, whatever the
#       id and kind.
#   test_device_tokens_and_the_path
#       hex in either case is a token; empty, a non-hex byte, a path
#       separator or a space is not; the path and its refusal, exactly.
#   test_topic_checks
#       a bundle id is a topic; an empty one, a space, a slash, a colon and
#       a line break each refused by its exact message.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from json import JsonValue, parse_json_value
from push_provider import wake_data

from apns import (
    APNS_ALERT_BODY,
    APNS_DEVELOPMENT_HOST,
    APNS_EXPIRATION_S,
    APNS_PORT,
    APNS_PRIORITY,
    APNS_PRODUCTION_HOST,
    APNS_PUSH_TYPE,
    apns_device_path,
    apns_wake_json,
    check_apns_topic,
    is_apns_device_token,
)


def test_the_wake_is_an_alert_push_with_fixed_words() raises:
    assert_equal(
        apns_wake_json(String("evt-0001"), String("job.failed")),
        '{"id":"evt-0001","kind":"job.failed","aps":{"alert":{"body":"New'
        ' notification"},"mutable-content":1}}',
    )
    assert_equal(APNS_PUSH_TYPE, "alert")
    assert_equal(APNS_PRIORITY, "10")
    assert_equal(APNS_ALERT_BODY, "New notification")
    assert_equal(APNS_EXPIRATION_S, 3600)
    assert_equal(APNS_PRODUCTION_HOST, "api.push.apple.com")
    assert_equal(APNS_DEVELOPMENT_HOST, "api.sandbox.push.apple.com")
    assert_equal(Int(APNS_PORT), 443)


def _check_content_blind(id: String, kind: String) raises:
    var payload = parse_json_value(apns_wake_json(id, kind))
    assert_equal(payload.num_members(), 3)
    assert_equal(payload.key_at(0), "id")
    assert_equal(payload.key_at(1), "kind")
    assert_equal(payload.key_at(2), "aps")
    assert_equal(payload.get(String("id")).as_string(), id)
    assert_equal(payload.get(String("kind")).as_string(), kind)

    # Without `aps`, the payload is exactly the wake's data.
    var data = JsonValue.empty_object()
    data.set_member(String("id"), payload.get(String("id")))
    data.set_member(String("kind"), payload.get(String("kind")))
    assert_equal(data.serialize(), wake_data(id, kind).serialize())

    var aps = payload.get(String("aps"))
    assert_equal(
        aps.serialize(),
        '{"alert":{"body":"New notification"},"mutable-content":1}',
        "aps holds the fixed alert and nothing of the notification",
    )


def test_content_blind_only_id_and_kind_besides_the_fixed_alert() raises:
    _check_content_blind(String("evt-0001"), String("job.failed"))
    _check_content_blind(String('evt "quoted" \\ back'), String("kind\nline"))
    _check_content_blind(String("évt-ü"), String("kind"))
    _check_content_blind(String(""), String(""))
    assert_equal(
        apns_wake_json(String('a"b'), String("c\\d")),
        '{"id":"a\\"b","kind":"c\\\\d","aps":{"alert":{"body":"New'
        ' notification"},"mutable-content":1}}',
    )


def test_device_tokens_and_the_path() raises:
    assert_true(is_apns_device_token(String("0123456789abcdef")))
    assert_true(is_apns_device_token(String("ABCDEF0123456789")))
    assert_true(is_apns_device_token(String("a")))
    assert_false(is_apns_device_token(String("")))
    assert_false(is_apns_device_token(String("abcg")))
    assert_false(is_apns_device_token(String("ab/cd")))
    assert_false(is_apns_device_token(String("ab cd")))
    assert_false(is_apns_device_token(String("../ab")))
    assert_false(is_apns_device_token(String("ab?x=1")))
    assert_false(is_apns_device_token(String("ab:")))
    assert_false(is_apns_device_token(String("ab@")))
    assert_false(is_apns_device_token(String("ab`")))
    assert_false(is_apns_device_token(String("abG")))

    assert_equal(apns_device_path(String("0a1B")), "/3/device/0a1B")
    var msg = String("<accepted>")
    try:
        _ = apns_device_path(String("0a1B/../x"))
    except e:
        msg = String(e)
    assert_equal(msg, "apns: a device token is a non-empty run of hex digits")
    msg = String("<accepted>")
    try:
        _ = apns_device_path(String(""))
    except e:
        msg = String(e)
    assert_equal(msg, "apns: a device token is a non-empty run of hex digits")


def _topic_refusal(topic: String) -> String:
    try:
        check_apns_topic(topic)
        return String("<accepted>")
    except e:
        return String(e)


def test_topic_checks() raises:
    assert_equal(_topic_refusal(String("com.example.app")), "<accepted>")
    assert_equal(_topic_refusal(String("com.Example-App.A1")), "<accepted>")
    assert_equal(_topic_refusal(String("z")), "<accepted>")
    assert_equal(
        _topic_refusal(String("")),
        "apns: the topic (the app's bundle id) is empty",
    )
    var outside = String(
        "apns: the topic (the app's bundle id) holds a byte outside"
        " [A-Za-z0-9.-]"
    )
    assert_equal(_topic_refusal(String("com.example app")), outside)
    assert_equal(_topic_refusal(String("com/example")), outside)
    assert_equal(_topic_refusal(String("com.example:x")), outside)
    assert_equal(_topic_refusal(String("com.example\r\nx: y")), outside)
    assert_equal(_topic_refusal(String("com_example")), outside)
    assert_equal(_topic_refusal(String("com.example@")), outside)
    assert_equal(_topic_refusal(String("com.example[")), outside)
    assert_equal(_topic_refusal(String("com.example`")), outside)
    assert_equal(_topic_refusal(String("com.example{")), outside)


def main() raises:
    test_the_wake_is_an_alert_push_with_fixed_words()
    print("PASS the wake is an alert push with fixed words")
    test_content_blind_only_id_and_kind_besides_the_fixed_alert()
    print("PASS only id and kind besides the fixed alert")
    test_device_tokens_and_the_path()
    print("PASS device tokens and the path")
    test_topic_checks()
    print("PASS topic checks")
