# =============================================================================
# push_provider/tests/test_delivery_provider.mojo
# =============================================================================
#
# The seam's values: the transport tag (the four known names, compared byte
# for byte, any other name still a value), the FCM credential, the three
# outcomes (each exactly one kind) and the wake's data (exactly `id` and
# `kind`, escaped, empty values kept).
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from json import parse_json_value
from push_provider import (
    DeliveryOutcome,
    DeviceCredential,
    DeviceTransport,
    wake_data,
)


def test_device_transport_names_and_known_set() raises:
    """`fcm`, `apns`, `webpush` and `wns` are known; a name differing in
    case, an empty name and any other name are values that are not."""
    assert_equal(DeviceTransport.fcm().name(), "fcm")
    assert_equal(DeviceTransport.apns().name(), "apns")
    assert_equal(DeviceTransport.webpush().name(), "webpush")
    assert_equal(DeviceTransport.wns().name(), "wns")
    assert_true(DeviceTransport.fcm().is_known())
    assert_true(DeviceTransport.apns().is_known())
    assert_true(DeviceTransport.webpush().is_known())
    assert_true(DeviceTransport.wns().is_known())
    assert_false(DeviceTransport(String("FCM")).is_known())
    assert_false(DeviceTransport(String("")).is_known())
    assert_false(DeviceTransport(String("carrier-pigeon")).is_known())
    assert_equal(DeviceTransport(String("carrier-pigeon")).name(), "carrier-pigeon")

    assert_true(DeviceTransport(String("fcm")) == DeviceTransport.fcm())
    assert_false(DeviceTransport(String("FCM")) == DeviceTransport.fcm())
    assert_true(DeviceTransport.apns() != DeviceTransport.fcm())
    assert_false(DeviceTransport.wns() != DeviceTransport.wns())
    assert_equal(String(DeviceTransport.webpush()), "webpush")


def test_fcm_credential_has_no_webpush_keys() raises:
    """`DeviceCredential.fcm` tags the token `fcm` and leaves both Web Push
    keys empty."""
    var cred = DeviceCredential.fcm(String("reg-token-1"))
    assert_equal(cred.transport, DeviceTransport.fcm())
    assert_equal(cred.token, "reg-token-1")
    assert_equal(cred.webpush_p256dh, "")
    assert_equal(cred.webpush_auth, "")


def test_delivery_outcome_is_exactly_one_kind() raises:
    """Each outcome answers true to its own predicate only, and is named
    `accepted`, `dead` or `transient`."""
    var accepted = DeliveryOutcome.accepted()
    var dead = DeliveryOutcome.dead()
    var transient = DeliveryOutcome.transient()
    assert_true(accepted.is_accepted())
    assert_false(accepted.is_dead())
    assert_false(accepted.is_transient())
    assert_false(dead.is_accepted())
    assert_true(dead.is_dead())
    assert_false(dead.is_transient())
    assert_false(transient.is_accepted())
    assert_false(transient.is_dead())
    assert_true(transient.is_transient())
    assert_equal(accepted.name(), "accepted")
    assert_equal(dead.name(), "dead")
    assert_equal(transient.name(), "transient")
    assert_equal(String(dead), "dead")
    assert_true(dead == DeliveryOutcome.dead())
    assert_false(dead == transient)
    assert_true(accepted != transient)
    assert_false(accepted != DeliveryOutcome.accepted())


def test_wake_data_is_exactly_id_and_kind() raises:
    """The wake's data is the object `{"id": ..., "kind": ...}`, those two
    members in that order. A quote or backslash in a value stays inside its
    string, and empty values are sent as given."""
    var data = wake_data(String("notif-42"), String("mail_received"))
    assert_equal(data.serialize(), '{"id":"notif-42","kind":"mail_received"}')
    assert_equal(data.num_members(), 2)
    assert_equal(data.key_at(0), "id")
    assert_equal(data.key_at(1), "kind")

    var hostile = wake_data(String('a"b\\c'), String('k","title":"x'))
    var text = hostile.serialize()
    assert_equal(text, '{"id":"a\\"b\\\\c","kind":"k\\",\\"title\\":\\"x"}')
    var back = parse_json_value(text)
    assert_equal(back.num_members(), 2)
    assert_equal(back.get("id").as_string(), 'a"b\\c')
    assert_equal(back.get("kind").as_string(), 'k","title":"x')
    assert_false(back.has("title"))

    assert_equal(
        wake_data(String(""), String("")).serialize(), '{"id":"","kind":""}'
    )


def main() raises:
    test_device_transport_names_and_known_set()
    print("PASS the transport names and the known set")
    test_fcm_credential_has_no_webpush_keys()
    print("PASS an fcm credential has no Web Push keys")
    test_delivery_outcome_is_exactly_one_kind()
    print("PASS each outcome is exactly one kind")
    test_wake_data_is_exactly_id_and_kind()
    print("PASS the wake data is exactly id and kind")
