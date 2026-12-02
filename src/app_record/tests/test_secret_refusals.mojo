# =============================================================================
# test_secret_refusals.mojo -- the record refuses what looks like a secret:
# a member name, a value carried by a setting declaration, a string value, and
# a secret setting that is not a reference.
# =============================================================================
#
# What it holds:
#   * secret_field_refused: an undefined member whose name holds a secret word
#     or pair (split at `_`, `-` and lower-to-upper, case ignored), at the root
#     and at any depth, in objects and in arrays, before unknown_field would
#     fire; `credential_keys` is defined only in `/auth`; a member `d` in a
#     credential key; names that hold no listed word (`max_tokens`,
#     `tokenizer`, `client.secret`, `secretary`) reach unknown_field instead;
#   * setting_value_refused: `value`, `values`, `default` and `example` in a
#     setting declaration, and only there;
#   * secret_value_refused: PEM armour, a JWT-shaped substring and a URL with
#     userinfo anywhere in a string, at any depth, and the near misses that
#     are none of these;
#   * secret_setting_not_ref: a secret-looking setting that is not a
#     secret_ref (at its `type`), and a secret_ref whose name does not end in
#     `_ref` (at its `name`);
#   * the order: secret_field_refused, then setting_value_refused, then
#     secret_value_refused, each in document order;
#   * each refusal's message is fixed text that never repeats a submitted
#     value.
# Every refusal is asserted by its code and its JSON Pointer.
# =============================================================================

from std.testing import assert_equal

from app_record import (
    RecordError,
    SECRET_FIELD_REFUSED,
    SECRET_SETTING_NOT_REF,
    SECRET_VALUE_REFUSED,
    SETTING_VALUE_REFUSED,
    UNKNOWN_FIELD,
    parse_record,
)

comptime _UUID = "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"
comptime _KEY_COORDS = (
    '"x":"f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU",'
    '"y":"x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0"'
)


def _key(extra: String = "") -> String:
    return '{"kty":"EC","crv":"P-256",' + String(_KEY_COORDS) + extra + "}"


def _setting(name: String, type: String, extra: String = "") -> String:
    return (
        '{"name":"' + name + '","type":"' + type
        + '","required":true,"description":"A setting."' + extra + "}"
    )


def _record(
    root_extra: String = "",
    description: String = "Expense reports and approvals.",
    owner: String = "",
    keys: String = "",
    settings: String = "",
) -> String:
    # The canonical valid record with exactly the given parts changed.
    var owner_json = owner if owner.byte_length() > 0 else '{"person":"' + String(_UUID) + '"}'
    var key_list = keys if keys.byte_length() > 0 else _key()
    var setting_list = settings if settings.byte_length() > 0 else _setting(
        "database_password_ref", "secret_ref"
    )
    return (
        '{"name":"ledger","environment_id":"demo","organization_id":"' + String(_UUID)
        + '","display_name":"Ledger","description":"' + description
        + '","url":"https://ledger.demo.example/","owner":' + owner_json
        + ',"auth":{"credential_keys":[' + key_list
        + ']},"notification_kinds":[{"name":"export_failed",'
        '"default_severity":"error","description":"A nightly export did not finish."}],'
        '"health_url":"https://ledger.demo.example/healthz",'
        '"status_url":"https://ledger.demo.example/status","settings":['
        + setting_list + "]" + root_extra + "}"
    )


def _try_parse(text: String) -> Optional[RecordError]:
    try:
        _ = parse_record(text)
    except e:
        return Optional[RecordError](e^)
    return Optional[RecordError]()


def _refusal(text: String) raises -> RecordError:
    var found = _try_parse(text)
    if not found:
        raise Error("the record was accepted but must be refused")
    return found.take()


def _expect(text: String, code: StaticString, field: String) raises:
    var e = _refusal(text)
    assert_equal(e.code, String(code))
    assert_equal(e.field, field)


def _field_refused(root_extra: String, field: String) raises:
    _expect(_record(root_extra=root_extra), SECRET_FIELD_REFUSED, field)


def _description_refused(description: String) raises:
    _expect(_record(description=description), SECRET_VALUE_REFUSED, "/description")


def _description_passes(description: String) raises:
    assert_equal(parse_record(_record(description=description)).description, description)


def test_client_secret_at_the_root_is_refused_before_unknown_field() raises:
    _field_refused(',"client_secret":"x"', "/client_secret")


def test_secret_word_spellings_are_refused() raises:
    _field_refused(',"privateKey":1', "/privateKey")
    _field_refused(',"DB-Password":1', "/DB-Password")
    _field_refused(',"apiKey":1', "/apiKey")
    _field_refused(',"API_KEY":1', "/API_KEY")
    _field_refused(',"accessKey":1', "/accessKey")
    _field_refused(',"passwd":1', "/passwd")
    _field_refused(',"my-secrets":1', "/my-secrets")


def test_secret_word_in_a_nested_unknown_member_is_refused_at_any_depth() raises:
    _field_refused(',"extra":{"a":{"b":{"password":"x"}}}', "/extra/a/b/password")
    _field_refused(',"extra":[{"token":1}]', "/extra/0/token")
    _field_refused(',"extra":[1,[{"credentials":{}}]]', "/extra/1/0/credentials")


def test_credential_keys_is_refused_outside_auth() raises:
    _field_refused(',"credential_keys":[]', "/credential_keys")
    _expect(
        _record(owner='{"person":"' + String(_UUID) + '","credential_keys":[]}'),
        SECRET_FIELD_REFUSED,
        "/owner/credential_keys",
    )
    _expect(
        _record(settings=_setting("retries", "integer", ',"credential_keys":[]')),
        SECRET_FIELD_REFUSED,
        "/settings/0/credential_keys",
    )


def test_credential_keys_in_auth_is_accepted() raises:
    var r = parse_record(_record())
    assert_equal(len(r.auth.value().credential_keys), 1)


def test_private_member_d_in_a_credential_key_is_refused() raises:
    _expect(
        _record(keys=_key(',"d":"AAAA"')),
        SECRET_FIELD_REFUSED,
        "/auth/credential_keys/0/d",
    )
    _expect(
        _record(keys=_key() + "," + _key(',"d":1')),
        SECRET_FIELD_REFUSED,
        "/auth/credential_keys/1/d",
    )


def test_member_named_capital_d_in_a_credential_key_is_unknown_not_secret() raises:
    _expect(_record(keys=_key(',"D":"AAAA"')), UNKNOWN_FIELD, "/auth/credential_keys/0/D")


def test_names_holding_no_secret_word_reach_unknown_field() raises:
    _expect(_record(root_extra=',"max_tokens":1'), UNKNOWN_FIELD, "/max_tokens")
    _expect(_record(root_extra=',"tokenizer":1'), UNKNOWN_FIELD, "/tokenizer")
    _expect(_record(root_extra=',"client.secret":1'), UNKNOWN_FIELD, "/client.secret")
    _expect(_record(root_extra=',"secretary":1'), UNKNOWN_FIELD, "/secretary")
    _expect(_record(root_extra=',"tokens":1'), UNKNOWN_FIELD, "/tokens")
    _expect(_record(root_extra=',"clientsecret":1'), UNKNOWN_FIELD, "/clientsecret")
    _expect(_record(root_extra=',"api":1'), UNKNOWN_FIELD, "/api")


def test_secret_field_is_reported_before_an_earlier_unknown_member() raises:
    _field_refused(',"zzz":1,"client_secret":"x"', "/client_secret")


def test_first_secret_looking_member_in_document_order_is_reported() raises:
    _field_refused(',"password":1,"token":2', "/password")
    _field_refused(',"a":{"token":1},"password":2', "/a/token")


def test_setting_value_members_are_refused_in_a_setting() raises:
    _expect(_record(settings=_setting("retries", "integer", ',"value":3')), SETTING_VALUE_REFUSED, "/settings/0/value")
    _expect(_record(settings=_setting("retries", "integer", ',"values":[1]')), SETTING_VALUE_REFUSED, "/settings/0/values")
    _expect(_record(settings=_setting("retries", "integer", ',"default":3')), SETTING_VALUE_REFUSED, "/settings/0/default")
    _expect(_record(settings=_setting("retries", "integer", ',"example":3')), SETTING_VALUE_REFUSED, "/settings/0/example")


def test_setting_value_is_refused_in_a_later_setting_at_its_index() raises:
    var two = _setting("retries", "integer") + "," + _setting("limit", "integer", ',"value":3')
    _expect(_record(settings=two), SETTING_VALUE_REFUSED, "/settings/1/value")


def test_first_setting_value_member_in_document_order_is_reported() raises:
    _expect(
        _record(settings=_setting("retries", "integer", ',"example":1,"value":2')),
        SETTING_VALUE_REFUSED,
        "/settings/0/example",
    )
    var two = _setting("retries", "integer", ',"default":1') + "," + _setting("limit", "integer", ',"value":2')
    _expect(_record(settings=two), SETTING_VALUE_REFUSED, "/settings/0/default")


def test_member_named_value_elsewhere_is_unknown_field() raises:
    _expect(_record(root_extra=',"value":1'), UNKNOWN_FIELD, "/value")
    _expect(_record(root_extra=',"default":1'), UNKNOWN_FIELD, "/default")
    var kind = (
        '{"name":"export_failed","default_severity":"error",'
        '"description":"A nightly export did not finish.","value":1}'
    )
    var text = _record().replace(
        '{"name":"export_failed","default_severity":"error","description":"A nightly export did not finish."}',
        kind,
    )
    _expect(text, UNKNOWN_FIELD, "/notification_kinds/0/value")


def test_pem_armour_in_a_description_is_refused() raises:
    _description_refused("-----BEGIN PRIVATE KEY-----")
    _description_refused("-----BEGIN ")
    _description_refused("see: -----BEGIN CERTIFICATE")


def test_jwt_shaped_substring_in_a_description_is_refused() raises:
    _description_refused("eyJa.b.c")
    _description_refused("the token is eyJhbGciOi.eyJzdWIi.c2ln, do not share")
    _description_refused("eyJ-_.-_.-_")


def test_url_with_userinfo_in_a_setting_description_is_refused() raises:
    var s = _setting("db_url", "url").replace("A setting.", "postgres://u:p@db.example/db")
    _expect(_record(settings=s), SECRET_VALUE_REFUSED, "/settings/0/description")
    _description_refused("a://u@h")
    _description_refused("x-y.z+w://u:p@h")


def test_secret_value_in_an_unknown_member_is_refused_before_unknown_field() raises:
    _expect(_record(root_extra=',"extra":"-----BEGIN x"'), SECRET_VALUE_REFUSED, "/extra")
    _expect(_record(root_extra=',"extra":{"deep":{"x":"eyJa.b.c"}}'), SECRET_VALUE_REFUSED, "/extra/deep/x")


def test_secret_value_in_a_string_inside_an_array_is_refused() raises:
    _expect(_record(root_extra=',"extra":["ok","eyJa.b.c"]'), SECRET_VALUE_REFUSED, "/extra/1")
    _expect(_record(root_extra=',"extra":[["postgres://u:p@db.example"]]'), SECRET_VALUE_REFUSED, "/extra/0/0")


def test_near_misses_of_a_secret_value_are_accepted() raises:
    _description_passes("eyJabc")
    _description_passes("eyJa.b.")
    _description_passes("eyJa..c")
    _description_passes("-----BEGIN")
    _description_passes("https://h.example/@x")
    _description_passes("://u@h")
    _description_passes("1://u@h")
    _description_passes("a://@h")
    _description_passes("a://u @h")
    _description_passes("a://u?x@h")


def test_near_miss_in_an_unknown_member_reaches_unknown_field() raises:
    _expect(_record(root_extra=',"extra":"eyJabc"'), UNKNOWN_FIELD, "/extra")


def test_secret_setting_that_is_not_a_secret_ref_is_refused_at_its_type() raises:
    _expect(_record(settings=_setting("database_password", "string")), SECRET_SETTING_NOT_REF, "/settings/0/type")
    _expect(_record(settings=_setting("token_ref", "string")), SECRET_SETTING_NOT_REF, "/settings/0/type")
    _expect(_record(settings=_setting("api_key", "url")), SECRET_SETTING_NOT_REF, "/settings/0/type")


def test_secret_ref_not_ending_in_ref_is_refused_at_its_name() raises:
    _expect(_record(settings=_setting("db_handle", "secret_ref")), SECRET_SETTING_NOT_REF, "/settings/0/name")
    _expect(_record(settings=_setting("dbref", "secret_ref")), SECRET_SETTING_NOT_REF, "/settings/0/name")
    _expect(_record(settings=_setting("db_password", "secret_ref")), SECRET_SETTING_NOT_REF, "/settings/0/name")


def test_secret_ref_ending_in_ref_and_non_secret_names_are_accepted() raises:
    _ = parse_record(_record())
    _ = parse_record(_record(settings=_setting("max_tokens", "integer")))
    _ = parse_record(_record(settings=_setting("db_ref", "secret_ref")))
    _ = parse_record(_record(settings=_setting("api_key_ref", "secret_ref")))


def test_first_secret_setting_in_document_order_is_reported() raises:
    var two = _setting("db_handle", "secret_ref") + "," + _setting("database_password", "string")
    _expect(_record(settings=two), SECRET_SETTING_NOT_REF, "/settings/0/name")


def test_all_three_secret_checks_report_secret_field_first() raises:
    var settings = _setting("retries", "integer", ',"value":3')
    _expect(
        _record(root_extra=',"client_secret":1', description="-----BEGIN x", settings=settings),
        SECRET_FIELD_REFUSED,
        "/client_secret",
    )


def test_setting_value_is_reported_before_a_secret_value() raises:
    var settings = _setting("retries", "integer", ',"value":3')
    _expect(
        _record(description="-----BEGIN x", settings=settings),
        SETTING_VALUE_REFUSED,
        "/settings/0/value",
    )


def test_secret_value_is_reported_in_document_order() raises:
    var two = _setting("a", "integer").replace("A setting.", "eyJa.b.c") + "," + _setting("b", "integer").replace("A setting.", "-----BEGIN ")
    _expect(_record(settings=two, root_extra=',"extra":"-----BEGIN "'), SECRET_VALUE_REFUSED, "/settings/0/description")
    _expect(_record(description="-----BEGIN x", settings=two), SECRET_VALUE_REFUSED, "/description")


def test_refusal_messages_are_fixed_text_that_never_repeat_the_value() raises:
    var e = _refusal(_record(root_extra=',"client_secret":"hunter2"'))
    assert_equal(
        e.message,
        "the member's name looks like a secret, and the record defines no such member",
    )
    e = _refusal(_record(keys=_key(',"d":"hunter2"')))
    assert_equal(e.message, "a credential key holds a private member; send the public key only")
    e = _refusal(_record(settings=_setting("retries", "integer", ',"value":"hunter2"')))
    assert_equal(
        e.message,
        "a setting declaration carries no value; pass values as flags when the app starts",
    )
    e = _refusal(_record(description="eyJhunter2.b.c"))
    assert_equal(
        e.message,
        "the member holds a value that looks like a credential; pass credentials as a secret_ref setting",
    )
    e = _refusal(_record(settings=_setting("database_password", "string")))
    assert_equal(e.message, "a setting with a secret-looking name must be a secret_ref")
    e = _refusal(_record(settings=_setting("db_handle", "secret_ref")))
    assert_equal(e.message, "a secret_ref setting's name must end in _ref")
    assert_equal(
        String(_refusal(_record(root_extra=',"client_secret":"hunter2"'))),
        "secret_field_refused at /client_secret: the member's name looks like a secret, and the record defines no such member",
    )


def test_secret_word_in_a_credential_key_or_a_kind_is_refused() raises:
    _expect(_record(keys=_key(',"client_secret":"x"')), SECRET_FIELD_REFUSED, "/auth/credential_keys/0/client_secret")
    var kind = _record().replace('{"name":"export_failed",', '{"name":"export_failed","api_key":"x",')
    _expect(kind, SECRET_FIELD_REFUSED, "/notification_kinds/0/api_key")


def test_userinfo_stops_at_ecma_white_space_and_not_at_next_line() raises:
    # U+FEFF, U+00A0, U+2028 and U+3000 are ECMA-262 white space and end the
    # userinfo run; U+0085 is not, so the `@` after it is still userinfo.
    _description_passes(String("see a://u") + chr(0xFEFF) + "@h.example")
    _description_passes(String("see a://u") + chr(0xA0) + "@h.example")
    _description_passes(String("see a://u") + chr(0x2028) + "@h.example")
    _description_passes(String("see a://u") + chr(0x3000) + "@h.example")
    _description_refused(String("see a://u") + chr(0x85) + "@h.example")


def test_a_long_run_of_jwt_starts_without_a_dot_is_no_secret() raises:
    # Each `eyJ` starts a run that never reaches a `.`: no credential, so
    # the body goes on to the schema, which refuses the unknown member.
    var blob = String("")
    for _ in range(85000):
        blob += "eyJ"
    _expect(_record(root_extra=',"blob":"' + blob + '"'), UNKNOWN_FIELD, "/blob")
    var dotted = String("")
    for _ in range(40000):
        dotted += "eyJa.b"
    _expect(_record(root_extra=',"blob":"' + dotted + '"'), SECRET_VALUE_REFUSED, "/blob")


def main() raises:
    test_client_secret_at_the_root_is_refused_before_unknown_field()
    test_secret_word_spellings_are_refused()
    test_secret_word_in_a_nested_unknown_member_is_refused_at_any_depth()
    test_credential_keys_is_refused_outside_auth()
    test_credential_keys_in_auth_is_accepted()
    test_private_member_d_in_a_credential_key_is_refused()
    test_member_named_capital_d_in_a_credential_key_is_unknown_not_secret()
    test_names_holding_no_secret_word_reach_unknown_field()
    test_secret_field_is_reported_before_an_earlier_unknown_member()
    test_first_secret_looking_member_in_document_order_is_reported()
    test_setting_value_members_are_refused_in_a_setting()
    test_setting_value_is_refused_in_a_later_setting_at_its_index()
    test_first_setting_value_member_in_document_order_is_reported()
    test_member_named_value_elsewhere_is_unknown_field()
    test_pem_armour_in_a_description_is_refused()
    test_jwt_shaped_substring_in_a_description_is_refused()
    test_url_with_userinfo_in_a_setting_description_is_refused()
    test_secret_value_in_an_unknown_member_is_refused_before_unknown_field()
    test_secret_value_in_a_string_inside_an_array_is_refused()
    test_near_misses_of_a_secret_value_are_accepted()
    test_near_miss_in_an_unknown_member_reaches_unknown_field()
    test_secret_setting_that_is_not_a_secret_ref_is_refused_at_its_type()
    test_secret_ref_not_ending_in_ref_is_refused_at_its_name()
    test_secret_ref_ending_in_ref_and_non_secret_names_are_accepted()
    test_first_secret_setting_in_document_order_is_reported()
    test_all_three_secret_checks_report_secret_field_first()
    test_setting_value_is_reported_before_a_secret_value()
    test_secret_value_is_reported_in_document_order()
    test_refusal_messages_are_fixed_text_that_never_repeat_the_value()
    test_secret_word_in_a_credential_key_or_a_kind_is_refused()
    test_userinfo_stops_at_ecma_white_space_and_not_at_next_line()
    test_a_long_run_of_jwt_starts_without_a_dot_is_no_secret()
    print("PASS app_record test_secret_refusals")
