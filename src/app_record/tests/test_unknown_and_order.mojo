# =============================================================================
# app_record tests: unknown members and the order of the checks.
# =============================================================================
#
# What it holds:
# - a member the record does not define is `unknown_field` at its own JSON
#   Pointer, at the root and inside auth, a credential key, a kind and a
#   setting; inside owner it is `invalid_value` at /owner (owner is a oneOf);
# - a member name with `/` or `~` is written into the Pointer as `~1` and `~0`;
# - in one object the unknown members come first, in body order, then the
#   missing members in the order of the object's table;
# - the present members are checked in the order of the table, whatever the
#   order of the body, and a nested object or array item is checked fully
#   before the next member;
# - two equal credential keys are `duplicate_entry` at the second, reported
#   only after every item has been checked;
# - the schema runs before the rules beyond it, and the scans (duplicate key,
#   secret names) run before the schema.
# =============================================================================

from std.testing import assert_equal

from app_record import (
    DUPLICATE_ENTRY,
    DUPLICATE_KEY,
    INVALID_VALUE,
    MISSING_FIELD,
    RecordError,
    SECRET_FIELD_REFUSED,
    UNKNOWN_FIELD,
    parse_record,
)

comptime _XA = "f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU"
comptime _YA = "x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0"
comptime _KIND0 = (
    '{"name":"export_failed","default_severity":"error",'
    '"description":"A nightly export did not finish."}'
)
comptime _SETTING0 = (
    '{"name":"database_password_ref","type":"secret_ref",'
    '"required":true,"description":"The database password in the secret store."}'
)

# Positions of the members in the table order.
comptime _NAME = 0
comptime _ENV = 1
comptime _ORG = 2
comptime _DISPLAY = 3
comptime _DESC = 4
comptime _URL = 5
comptime _OWNER = 6
comptime _AUTH = 7
comptime _KINDS = 8
comptime _HEALTH = 9
comptime _STATUS = 10
comptime _SETTINGS = 11


def _refusal(text: String) raises -> RecordError:
    try:
        _ = parse_record(text)
    except e:
        return e.copy()
    raise Error("the record was accepted")


def _expect(text: String, code: StaticString, field: String) raises:
    var e = _refusal(text)
    assert_equal(e.code, String(code))
    assert_equal(e.field, field)


def _key(x: String, y: String) -> String:
    return '{"kty":"EC","crv":"P-256","x":"' + x + '","y":"' + y + '"}'


def _array(name: String, items: List[String]) -> String:
    var s = '"' + name + '":['
    for i in range(len(items)):
        if i > 0:
            s += ","
        s += items[i]
    return s + "]"


def _kind(name: String, severity: String, description: String) -> String:
    return (
        '{"name":"' + name + '","default_severity":"' + severity
        + '","description":"' + description + '"}'
    )


def _repeat(c: String, n: Int) -> String:
    var s = String("")
    for _ in range(n):
        s += c
    return s


def _base() -> List[String]:
    var m = List[String]()
    m.append('"name":"ledger"')
    m.append('"environment_id":"demo"')
    m.append('"organization_id":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"')
    m.append('"display_name":"Ledger"')
    m.append('"description":"Expense reports and approvals."')
    m.append('"url":"https://ledger.demo.example/"')
    m.append('"owner":{"person":"0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"}')
    m.append('"auth":{"credential_keys":[' + _key(_XA, _YA) + "]}")
    m.append('"notification_kinds":[' + _KIND0 + "]")
    m.append('"health_url":"https://ledger.demo.example/healthz"')
    m.append('"status_url":"https://ledger.demo.example/status"')
    m.append('"settings":[' + _SETTING0 + "]")
    return m^


def _join(m: List[String]) -> String:
    var s = String("{")
    for i in range(len(m)):
        if i > 0:
            s += ","
        s += m[i]
    return s + "}"


def _only(m: List[String], keep: List[Int]) -> String:
    var out = List[String]()
    for i in range(len(keep)):
        out.append(m[keep[i]].copy())
    return _join(out)


def _reversed(m: List[String]) -> String:
    var out = List[String]()
    for i in range(len(m) - 1, -1, -1):
        out.append(m[i].copy())
    return _join(out)


def _with_auth(keys: List[String]) -> String:
    var m = _base()
    m[_AUTH] = '"auth":{' + _array("credential_keys", keys) + "}"
    return _join(m)


def _with_kinds(kinds: List[String]) -> String:
    var m = _base()
    m[_KINDS] = _array("notification_kinds", kinds)
    return _join(m)


def test_base_record_is_accepted() raises:
    var r = parse_record(_join(_base()))
    assert_equal(r.name, "ledger")


def test_unknown_member_at_the_root_is_refused() raises:
    var m = _base()
    m.append('"extra":1')
    _expect(_join(m), UNKNOWN_FIELD, "/extra")
    var e = _refusal(_join(m))
    assert_equal(String(e), "unknown_field at /extra: the record defines no such member here")


def test_unknown_member_in_owner_is_invalid_value_at_owner() raises:
    var uuid = "0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"
    var m = _base()
    m[_OWNER] = '"owner":{"person":"' + uuid + '","extra":1}'
    _expect(_join(m), INVALID_VALUE, "/owner")
    m[_OWNER] = '"owner":{"extra":"' + uuid + '"}'
    _expect(_join(m), INVALID_VALUE, "/owner")
    m[_OWNER] = '"owner":{"person":"' + uuid + '","team":"' + uuid + '"}'
    _expect(_join(m), INVALID_VALUE, "/owner")


def test_unknown_member_in_auth_is_refused() raises:
    var m = _base()
    m[_AUTH] = '"auth":{"credential_keys":[' + _key(_XA, _YA) + '],"extra":1}'
    _expect(_join(m), UNKNOWN_FIELD, "/auth/extra")


def test_unknown_member_in_a_credential_key_is_refused() raises:
    var key = '{"kty":"EC","crv":"P-256","x":"' + _XA + '","y":"' + _YA + '","extra":1}'
    _expect(_with_auth([key.copy()]), UNKNOWN_FIELD, "/auth/credential_keys/0/extra")
    var second: List[String] = [_key(_XA, _YA), key.copy()]
    _expect(_with_auth(second), UNKNOWN_FIELD, "/auth/credential_keys/1/extra")


def test_unknown_member_in_a_kind_is_refused() raises:
    var kind = (
        '{"name":"export_failed","default_severity":"error",'
        '"description":"A nightly export did not finish.","extra":1}'
    )
    _expect(_with_kinds([kind.copy()]), UNKNOWN_FIELD, "/notification_kinds/0/extra")


def test_unknown_member_in_a_setting_is_refused() raises:
    var setting = (
        '{"name":"database_password_ref","type":"secret_ref","required":true,'
        '"description":"The database password in the secret store.","extra":1}'
    )
    var m = _base()
    m[_SETTINGS] = _array("settings", [setting.copy()])
    _expect(_join(m), UNKNOWN_FIELD, "/settings/0/extra")


def test_slash_and_tilde_in_an_unknown_name_are_escaped_in_the_pointer() raises:
    var m = _base()
    m.append('"a/b~c":1')
    _expect(_join(m), UNKNOWN_FIELD, "/a~1b~0c")
    var n = _base()
    n.append('"~1":1')
    _expect(_join(n), UNKNOWN_FIELD, "/~01")
    var kind = (
        '{"name":"export_failed","default_severity":"error",'
        '"description":"A nightly export did not finish.","x/y":1}'
    )
    _expect(_with_kinds([kind.copy()]), UNKNOWN_FIELD, "/notification_kinds/0/x~1y")


def test_two_unknown_members_report_the_first_in_the_body() raises:
    var m = _base()
    m.append('"zeta":1')
    m.append('"alpha":2')
    _expect(_join(m), UNKNOWN_FIELD, "/zeta")
    var n = _base()
    n.append('"alpha":2')
    n.append('"zeta":1')
    _expect(_join(n), UNKNOWN_FIELD, "/alpha")


def test_unknown_member_in_an_early_position_beats_one_at_the_end() raises:
    var m = _base()
    m.insert(3, '"extra":1')
    m.append('"other":1')
    _expect(_join(m), UNKNOWN_FIELD, "/extra")


def test_unknown_member_is_reported_before_a_missing_one() raises:
    var m = _base()
    m.append('"extra":1')
    _expect(_only(m, [1, 2, 12]), UNKNOWN_FIELD, "/extra")
    var kind = '{"name":"export_failed","default_severity":"error","extra":1}'
    _expect(_with_kinds([kind.copy()]), UNKNOWN_FIELD, "/notification_kinds/0/extra")


def test_unknown_member_is_reported_before_an_invalid_known_one() raises:
    var m = _base()
    m[_NAME] = '"name":"Bad Name"'
    m.append('"extra":1')
    _expect(_join(m), UNKNOWN_FIELD, "/extra")


def test_missing_members_are_reported_in_table_order() raises:
    var m = _base()
    # Neither organization_id nor name is present: name is first in the table.
    _expect(_only(m, [1, 3, 4, 5, 6, 8, 9, 11]), MISSING_FIELD, "/name")
    _expect(_only(m, [0]), MISSING_FIELD, "/environment_id")
    _expect(_only(m, [0, 1]), MISSING_FIELD, "/organization_id")
    # Listed in reverse in the body, the table still decides.
    var reversed_body = List[String]()
    reversed_body.append(m[_SETTINGS].copy())
    reversed_body.append(m[_ORG].copy())
    _expect(_join(reversed_body), MISSING_FIELD, "/name")
    _expect(_only(m, [0, 1, 2, 4, 5, 6, 8, 9, 11]), MISSING_FIELD, "/display_name")
    _expect(_only(m, [0, 1, 2, 3, 4, 5, 8, 9, 11]), MISSING_FIELD, "/owner")
    _expect(_only(m, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]), MISSING_FIELD, "/settings")
    var e = _refusal(_only(m, [0]))
    assert_equal(String(e), "missing_field at /environment_id: a required member is absent")


def test_missing_member_in_a_kind_is_reported_at_the_kind() raises:
    var no_description = '{"name":"export_failed","default_severity":"error"}'
    _expect(
        _with_kinds([no_description.copy()]),
        MISSING_FIELD,
        "/notification_kinds/0/description",
    )
    _expect(
        _with_kinds([_KIND0, '{"default_severity":"info","description":"d"}']),
        MISSING_FIELD,
        "/notification_kinds/1/name",
    )
    _expect(
        _with_kinds(['{"description":"d"}']),
        MISSING_FIELD,
        "/notification_kinds/0/name",
    )


def test_missing_credential_keys_and_missing_key_member() raises:
    var m = _base()
    m[_AUTH] = '"auth":{}'
    _expect(_join(m), MISSING_FIELD, "/auth/credential_keys")
    var no_y = '{"kty":"EC","crv":"P-256","x":"' + _XA + '"}'
    _expect(_with_auth([no_y.copy()]), MISSING_FIELD, "/auth/credential_keys/0/y")
    var no_kty = '{"crv":"P-256","x":"' + _XA + '","y":"' + _YA + '"}'
    _expect(_with_auth([no_kty.copy()]), MISSING_FIELD, "/auth/credential_keys/0/kty")


def test_missing_member_in_a_setting_is_reported_at_the_setting() raises:
    var no_required = (
        '{"name":"retries","type":"integer","description":"How often to retry."}'
    )
    var m = _base()
    m[_SETTINGS] = _array("settings", [no_required.copy()])
    _expect(_join(m), MISSING_FIELD, "/settings/0/required")


def test_members_are_checked_in_table_order_not_body_order() raises:
    var m = _base()
    m[_URL] = '"url":"http://ledger.demo.example/"'
    m[_NAME] = '"name":"Bad Name"'
    _expect(_reversed(m), INVALID_VALUE, "/name")
    _expect(_join(m), INVALID_VALUE, "/name")
    var n = _base()
    n[_HEALTH] = '"health_url":"http://ledger.demo.example/healthz"'
    n[_DISPLAY] = '"display_name":""'
    _expect(_reversed(n), INVALID_VALUE, "/display_name")
    var o = _base()
    o[_OWNER] = '"owner":{}'
    o[_AUTH] = '"auth":{"credential_keys":[{}]}'
    _expect(_reversed(o), INVALID_VALUE, "/owner")


def test_a_nested_object_is_checked_fully_before_the_next_member() raises:
    var m = _base()
    var kind = _kind("export_failed", "error", _repeat("a", 201))
    m[_KINDS] = _array("notification_kinds", [kind.copy()])
    m[_HEALTH] = '"health_url":"http://ledger.demo.example/healthz"'
    _expect(_join(m), INVALID_VALUE, "/notification_kinds/0/description")
    _expect(_reversed(m), INVALID_VALUE, "/notification_kinds/0/description")
    var bad_key = '{"kty":"EC","crv":"P-256","x":"' + _XA + '","y":"short"}'
    var n = _base()
    n[_AUTH] = '"auth":{"credential_keys":[' + bad_key + "]}"
    n[_KINDS] = _array("notification_kinds", [kind.copy()])
    _expect(_reversed(n), INVALID_VALUE, "/auth/credential_keys/0/y")


def test_array_items_are_checked_in_order_each_fully() raises:
    var bad_desc = _kind("export_failed", "error", _repeat("a", 201))
    var bad_name = _kind("Bad", "error", "d")
    _expect(
        _with_kinds([bad_desc.copy(), bad_name.copy()]),
        INVALID_VALUE,
        "/notification_kinds/0/description",
    )
    _expect(
        _with_kinds([_KIND0, bad_name.copy()]),
        INVALID_VALUE,
        "/notification_kinds/1/name",
    )
    var bad_both = '{"description":"d","default_severity":"loud","name":"Bad"}'
    _expect(
        _with_kinds([bad_both.copy()]), INVALID_VALUE, "/notification_kinds/0/name"
    )
    var bad_y = '{"kty":"EC","crv":"P-256","x":"' + _XA + '","y":"short"}'
    var bad_kty = '{"kty":"RSA","crv":"P-256","x":"' + _XA + '","y":"' + _YA + '"}'
    _expect(
        _with_auth([bad_y.copy(), bad_kty.copy()]), INVALID_VALUE, "/auth/credential_keys/0/y"
    )
    _expect(
        _with_auth([bad_kty.copy(), bad_y.copy()]), INVALID_VALUE, "/auth/credential_keys/0/kty"
    )


def test_two_equal_credential_keys_are_a_duplicate_at_the_second() raises:
    var a = _key(_XA, _YA)
    var b = _key(_YA, _XA)
    _expect(_with_auth([a.copy(), a.copy()]), DUPLICATE_ENTRY, "/auth/credential_keys/1")
    _expect(_with_auth([a.copy(), b.copy(), a.copy()]), DUPLICATE_ENTRY, "/auth/credential_keys/2")
    _expect(_with_auth([a.copy(), b.copy(), b.copy()]), DUPLICATE_ENTRY, "/auth/credential_keys/2")
    _expect(_with_auth([a.copy(), a.copy(), a.copy()]), DUPLICATE_ENTRY, "/auth/credential_keys/1")
    var e = _refusal(_with_auth([a.copy(), a.copy()]))
    assert_equal(String(e), "duplicate_entry at /auth/credential_keys/1: the same credential key is listed twice")
    # Keys that differ in one coordinate are two keys.
    var same_x = _key(_XA, _XA)
    var r = parse_record(_with_auth([a.copy(), same_x.copy()]))
    assert_equal(len(r.auth.value().credential_keys), 2)


def test_duplicate_is_reported_after_every_item_has_been_checked() raises:
    var a = _key(_XA, _YA)
    var bad_y = '{"kty":"EC","crv":"P-256","x":"' + _XA + '","y":"short"}'
    _expect(
        _with_auth([a.copy(), a.copy(), bad_y.copy()]), INVALID_VALUE, "/auth/credential_keys/2/y"
    )
    var m = _base()
    m[_AUTH] = '"auth":{"credential_keys":[' + a + "," + a + "]}"
    m[_HEALTH] = '"health_url":"http://ledger.demo.example/healthz"'
    _expect(_join(m), DUPLICATE_ENTRY, "/auth/credential_keys/1")


def test_invalid_display_name_hides_the_reserved_kind_rule() raises:
    var m = _base()
    m[_DISPLAY] = '"display_name":"' + _repeat("a", 65) + '"'
    m[_KINDS] = _array("notification_kinds", [_kind("health", "info", "d")])
    _expect(_join(m), INVALID_VALUE, "/display_name")


def test_schema_errors_come_before_every_rule_beyond_the_schema() raises:
    var health = _kind("health", "info", "d")
    var dup: List[String] = [_KIND0, _KIND0]
    var m = _base()
    m[_KINDS] = _array("notification_kinds", [health.copy()])
    m[_HEALTH] = '"health_url":"http://ledger.demo.example/healthz"'
    _expect(_join(m), INVALID_VALUE, "/health_url")
    var n = _base()
    n[_KINDS] = _array("notification_kinds", dup)
    n[_URL] = '"url":"ftp://ledger.demo.example/"'
    _expect(_join(n), INVALID_VALUE, "/url")
    # Without the schema fault the rule runs.
    var k = _base()
    k[_KINDS] = _array("notification_kinds", dup)
    _expect(_join(k), DUPLICATE_ENTRY, "/notification_kinds/1/name")
    var p = _base()
    p[_AUTH] = '"extra":1'
    _expect(_join(p), UNKNOWN_FIELD, "/extra")


def test_scans_run_before_the_schema() raises:
    var m = _base()
    m.append('"extra":1')
    m.append('"extra":2')
    _expect(_join(m), DUPLICATE_KEY, "/extra")
    var n = _base()
    n.append('"password":1')
    _expect(_join(n), SECRET_FIELD_REFUSED, "/password")
    var o = _base()
    o[_NAME] = '"name":"Bad Name"'
    o.append('"password":1')
    _expect(_join(o), SECRET_FIELD_REFUSED, "/password")


def main() raises:
    test_base_record_is_accepted()
    test_unknown_member_at_the_root_is_refused()
    test_unknown_member_in_owner_is_invalid_value_at_owner()
    test_unknown_member_in_auth_is_refused()
    test_unknown_member_in_a_credential_key_is_refused()
    test_unknown_member_in_a_kind_is_refused()
    test_unknown_member_in_a_setting_is_refused()
    test_slash_and_tilde_in_an_unknown_name_are_escaped_in_the_pointer()
    test_two_unknown_members_report_the_first_in_the_body()
    test_unknown_member_in_an_early_position_beats_one_at_the_end()
    test_unknown_member_is_reported_before_a_missing_one()
    test_unknown_member_is_reported_before_an_invalid_known_one()
    test_missing_members_are_reported_in_table_order()
    test_missing_member_in_a_kind_is_reported_at_the_kind()
    test_missing_credential_keys_and_missing_key_member()
    test_missing_member_in_a_setting_is_reported_at_the_setting()
    test_members_are_checked_in_table_order_not_body_order()
    test_a_nested_object_is_checked_fully_before_the_next_member()
    test_array_items_are_checked_in_order_each_fully()
    test_two_equal_credential_keys_are_a_duplicate_at_the_second()
    test_duplicate_is_reported_after_every_item_has_been_checked()
    test_invalid_display_name_hides_the_reserved_kind_rule()
    test_schema_errors_come_before_every_rule_beyond_the_schema()
    test_scans_run_before_the_schema()
    print("PASS app_record test_unknown_and_order")
