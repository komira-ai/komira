# =============================================================================
# test_field_limits -- every limit of the record schema fails closed.
# =============================================================================
#
# What this file holds:
#   * each length, count and grammar limit of the record's members is accepted
#     at the limit and refused one step past it, with code `invalid_value` and
#     the JSON Pointer of the member at fault;
#   * lengths of text are counted in code points, not bytes;
#   * a member of the wrong JSON type is `invalid_value` at the member;
#   * `owner` is exactly one of a person or a team, by UUID;
#   * a body over `RECORD_MAX_DOCUMENT_BYTES` is `body_too_large` with an
#     empty field, and the size is checked before the JSON is read.
# Each case changes one member of a valid record and leaves the rest valid.
# =============================================================================

from std.testing import assert_equal

from app_record import RECORD_MAX_DOCUMENT_BYTES, parse_record

comptime _BAD = "invalid_value"


def _q(s: String) -> String:
    return '"' + s + '"'


def _rep(s: String, n: Int) -> String:
    var out = String("")
    for _ in range(n):
        out += s
    return out^


def _key(x: String, y: String) -> String:
    return '{"kty":"EC","crv":"P-256","x":"' + x + '","y":"' + y + '"}'


def _keys(n: Int) -> String:
    var out = String("")
    for i in range(n):
        if i > 0:
            out += ","
        var c = String(chr(97 + i))
        out += _key(_rep(c, 43), _rep(c, 43))
    return out^


def _kind(
    name: String,
    severity: String = '"error"',
    description: String = '"d"',
) -> String:
    return (
        '{"name":' + name + ',"default_severity":' + severity
        + ',"description":' + description + "}"
    )


def _kinds(n: Int) -> String:
    var out = String("[")
    for i in range(n):
        if i > 0:
            out += ","
        out += _kind(_q(String("kind") + String(i)))
    return out + "]"


def _setting(
    name: String,
    type: String = '"string"',
    required: String = "true",
    description: String = '"d"',
) -> String:
    return (
        '{"name":' + name + ',"type":' + type + ',"required":' + required
        + ',"description":' + description + "}"
    )


def _settings(n: Int) -> String:
    var out = String("[")
    for i in range(n):
        if i > 0:
            out += ","
        out += _setting(_q(String("setting") + String(i)))
    return out + "]"


def _rec(
    name: String = '"ledger"',
    environment_id: String = '"demo"',
    organization_id: String = '"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"',
    display_name: String = '"Ledger"',
    description: String = '"Expense reports."',
    url: String = '"https://ledger.demo.example/"',
    owner: String = '{"person":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"}',
    auth: String = '{"credential_keys":[{"kty":"EC","crv":"P-256","x":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","y":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}]}',
    kinds: String = '[{"name":"export_failed","default_severity":"error","description":"d"}]',
    health_url: String = '"https://ledger.demo.example/healthz"',
    status_url: String = '"https://ledger.demo.example/status"',
    settings: String = '[{"name":"region","type":"string","required":true,"description":"d"}]',
) -> String:
    return (
        '{"name":' + name + ',"environment_id":' + environment_id
        + ',"organization_id":' + organization_id
        + ',"display_name":' + display_name + ',"description":' + description
        + ',"url":' + url + ',"owner":' + owner + ',"auth":' + auth
        + ',"notification_kinds":' + kinds + ',"health_url":' + health_url
        + ',"status_url":' + status_url + ',"settings":' + settings + "}"
    )


def _refusal(text: String) raises -> List[String]:
    # [code, field, message] of the refusal of `text`.
    var out = List[String]()
    try:
        _ = parse_record(text)
    except e:
        out.append(e.code.copy())
        out.append(e.field.copy())
        out.append(e.message.copy())
    if len(out) == 0:
        raise Error("the record was accepted but must be refused")
    return out^


def _refused(text: String, code: String, field: String) raises:
    var r = _refusal(text)
    assert_equal(r[0], code)
    assert_equal(r[1], field)


def _accepted(text: String) raises:
    try:
        _ = parse_record(text)
    except e:
        raise Error(String("the record was refused: ") + String(e))


def test_the_valid_base_record_is_accepted() raises:
    _accepted(_rec())


def test_name_of_1_character_is_refused_and_2_accepted() raises:
    _refused(_rec(name=_q("a")), _BAD, "/name")
    _accepted(_rec(name=_q("aa")))


def test_name_of_40_characters_is_accepted_and_41_refused() raises:
    _accepted(_rec(name=_q(_rep("a", 40))))
    _refused(_rec(name=_q(_rep("a", 41))), _BAD, "/name")
    _refused(_rec(name=_q("")), _BAD, "/name")


def test_name_grammar_is_lowercase_hyphen_joined() raises:
    _accepted(_rec(name=_q("led-ger2")))
    _refused(_rec(name=_q("Ledger")), _BAD, "/name")
    _refused(_rec(name=_q("1ledger")), _BAD, "/name")
    _refused(_rec(name=_q("led--ger")), _BAD, "/name")
    _refused(_rec(name=_q("ledger-")), _BAD, "/name")
    _refused(_rec(name=_q("-ledger")), _BAD, "/name")
    _refused(_rec(name=_q("led_ger")), _BAD, "/name")
    _refused(_rec(name=_q("lédger")), _BAD, "/name")


def test_environment_id_of_1_is_refused_and_2_to_32_accepted() raises:
    _refused(_rec(environment_id=_q("a")), _BAD, "/environment_id")
    _accepted(_rec(environment_id=_q("aa")))
    _accepted(_rec(environment_id=_q(_rep("a", 32))))
    _refused(_rec(environment_id=_q(_rep("a", 33))), _BAD, "/environment_id")
    _refused(_rec(environment_id=_q("")), _BAD, "/environment_id")


def test_environment_id_grammar_is_lowercase_hyphen_joined() raises:
    _accepted(_rec(environment_id=_q("eu-west-1")))
    _refused(_rec(environment_id=_q("Demo")), _BAD, "/environment_id")
    _refused(_rec(environment_id=_q("1demo")), _BAD, "/environment_id")
    _refused(_rec(environment_id=_q("de--mo")), _BAD, "/environment_id")
    _refused(_rec(environment_id=_q("demo-")), _BAD, "/environment_id")
    _refused(_rec(environment_id=_q("de_mo")), _BAD, "/environment_id")


def test_organization_id_must_be_a_lowercase_hyphenated_uuid() raises:
    var upper = "5B0C2F8E-3D4A-4C71-9E2B-7A1F6D3C8E90"
    var no_hyphen = "5b0c2f8e3d4a-4c71-9e2b-7a1f6d3c8e90"
    var short = "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e9"
    var long = "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e900"
    var not_hex = "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e9g"
    _refused(_rec(organization_id=_q(upper)), _BAD, "/organization_id")
    _refused(_rec(organization_id=_q(no_hyphen)), _BAD, "/organization_id")
    _refused(_rec(organization_id=_q(short)), _BAD, "/organization_id")
    _refused(_rec(organization_id=_q(long)), _BAD, "/organization_id")
    _refused(_rec(organization_id=_q(not_hex)), _BAD, "/organization_id")
    _refused(_rec(organization_id=_q("")), _BAD, "/organization_id")


def test_display_name_of_64_code_points_is_accepted_and_65_refused() raises:
    _accepted(_rec(display_name=_q(_rep("a", 64))))
    _refused(_rec(display_name=_q(_rep("a", 65))), _BAD, "/display_name")
    _refused(_rec(display_name=_q("")), _BAD, "/display_name")
    _accepted(_rec(display_name=_q("a")))


def test_display_name_counts_code_points_not_bytes() raises:
    _accepted(_rec(display_name=_q(_rep("é", 64))))
    _refused(_rec(display_name=_q(_rep("é", 65))), _BAD, "/display_name")
    _accepted(_rec(display_name=_q(_rep("€", 64))))
    _accepted(_rec(display_name=_q(_rep("😀", 64))))
    _refused(_rec(display_name=_q(_rep("😀", 65))), _BAD, "/display_name")


def test_description_of_0_is_accepted_and_501_refused() raises:
    _accepted(_rec(description=_q("")))
    _accepted(_rec(description=_q(_rep("a", 500))))
    _refused(_rec(description=_q(_rep("a", 501))), _BAD, "/description")


def test_description_counts_code_points_not_bytes() raises:
    _accepted(_rec(description=_q(_rep("é", 500))))
    _refused(_rec(description=_q(_rep("é", 501))), _BAD, "/description")


def test_kind_name_of_0_is_refused_and_1_to_63_accepted() raises:
    _refused(_rec(kinds="[" + _kind(_q("")) + "]"), _BAD, "/notification_kinds/0/name")
    _accepted(_rec(kinds="[" + _kind(_q("a")) + "]"))
    _accepted(_rec(kinds="[" + _kind(_q(_rep("a", 63))) + "]"))
    _refused(
        _rec(kinds="[" + _kind(_q(_rep("a", 64))) + "]"),
        _BAD,
        "/notification_kinds/0/name",
    )


def test_kind_name_grammar_is_lowercase_underscore_joined() raises:
    _accepted(_rec(kinds="[" + _kind(_q("export_failed2")) + "]"))
    var bad = List[String]()
    bad.append("Export")
    bad.append("1export")
    bad.append("export__failed")
    bad.append("export_")
    bad.append("_export")
    bad.append("export-failed")
    for i in range(len(bad)):
        _refused(
            _rec(kinds="[" + _kind(_q(bad[i])) + "]"),
            _BAD,
            "/notification_kinds/0/name",
        )


def test_kind_description_of_1_to_200_is_accepted_and_0_and_201_refused() raises:
    var p = "/notification_kinds/0/description"
    _refused(_rec(kinds="[" + _kind(_q("k"), description=_q("")) + "]"), _BAD, p)
    _accepted(_rec(kinds="[" + _kind(_q("k"), description=_q("d")) + "]"))
    _accepted(_rec(kinds="[" + _kind(_q("k"), description=_q(_rep("a", 200))) + "]"))
    _refused(
        _rec(kinds="[" + _kind(_q("k"), description=_q(_rep("a", 201))) + "]"),
        _BAD,
        p,
    )
    _accepted(_rec(kinds="[" + _kind(_q("k"), description=_q(_rep("é", 200))) + "]"))


def test_default_severity_is_one_of_the_four_values() raises:
    var names = List[String]()
    names.append("info")
    names.append("warning")
    names.append("error")
    names.append("critical")
    for i in range(len(names)):
        _accepted(_rec(kinds="[" + _kind(_q("k"), severity=_q(names[i])) + "]"))
    var p = "/notification_kinds/0/default_severity"
    _refused(_rec(kinds="[" + _kind(_q("k"), severity=_q("fatal")) + "]"), _BAD, p)
    _refused(_rec(kinds="[" + _kind(_q("k"), severity=_q("Error")) + "]"), _BAD, p)
    _refused(_rec(kinds="[" + _kind(_q("k"), severity=_q("")) + "]"), _BAD, p)
    _refused(_rec(kinds="[" + _kind(_q("k"), severity="1") + "]"), _BAD, p)
    _refused(_rec(kinds="[" + _kind(_q("k"), severity="null") + "]"), _BAD, p)


def test_setting_name_of_0_is_refused_and_1_to_64_accepted() raises:
    _refused(_rec(settings="[" + _setting(_q("")) + "]"), _BAD, "/settings/0/name")
    _accepted(_rec(settings="[" + _setting(_q("a")) + "]"))
    _accepted(_rec(settings="[" + _setting(_q(_rep("a", 64))) + "]"))
    _refused(
        _rec(settings="[" + _setting(_q(_rep("a", 65))) + "]"),
        _BAD,
        "/settings/0/name",
    )


def test_setting_name_grammar_is_lowercase_underscore_joined() raises:
    _accepted(_rec(settings="[" + _setting(_q("max_rows2")) + "]"))
    var bad = List[String]()
    bad.append("Region")
    bad.append("1region")
    bad.append("max__rows")
    bad.append("max_rows_")
    bad.append("_rows")
    bad.append("max-rows")
    for i in range(len(bad)):
        _refused(
            _rec(settings="[" + _setting(_q(bad[i])) + "]"),
            _BAD,
            "/settings/0/name",
        )


def test_setting_description_of_1_to_200_is_accepted_and_0_and_201_refused() raises:
    var p = "/settings/0/description"
    _refused(_rec(settings="[" + _setting(_q("s"), description=_q("")) + "]"), _BAD, p)
    _accepted(_rec(settings="[" + _setting(_q("s"), description=_q("d")) + "]"))
    _accepted(
        _rec(settings="[" + _setting(_q("s"), description=_q(_rep("a", 200))) + "]")
    )
    _refused(
        _rec(settings="[" + _setting(_q("s"), description=_q(_rep("a", 201))) + "]"),
        _BAD,
        p,
    )


def test_setting_type_is_one_of_the_values_without_secret_ref() raises:
    var names = List[String]()
    names.append("string")
    names.append("integer")
    names.append("boolean")
    names.append("duration")
    names.append("url")
    for i in range(len(names)):
        _accepted(_rec(settings="[" + _setting(_q("s"), type=_q(names[i])) + "]"))
    _accepted(
        _rec(settings="[" + _setting(_q("s_ref"), type=_q("secret_ref")) + "]")
    )
    var p = "/settings/0/type"
    _refused(_rec(settings="[" + _setting(_q("s"), type=_q("float")) + "]"), _BAD, p)
    _refused(_rec(settings="[" + _setting(_q("s"), type=_q("Integer")) + "]"), _BAD, p)
    _refused(_rec(settings="[" + _setting(_q("s"), type="3") + "]"), _BAD, p)


def test_setting_required_must_be_a_boolean() raises:
    _accepted(_rec(settings="[" + _setting(_q("s"), required="false") + "]"))
    var p = "/settings/0/required"
    _refused(_rec(settings="[" + _setting(_q("s"), required=_q("true")) + "]"), _BAD, p)
    _refused(_rec(settings="[" + _setting(_q("s"), required="1") + "]"), _BAD, p)
    _refused(_rec(settings="[" + _setting(_q("s"), required="null") + "]"), _BAD, p)


def test_credential_keys_hold_at_most_4() raises:
    _accepted(_rec(auth='{"credential_keys":[]}'))
    _accepted(_rec(auth='{"credential_keys":[' + _keys(4) + "]}"))
    _refused(
        _rec(auth='{"credential_keys":[' + _keys(5) + "]}"),
        _BAD,
        "/auth/credential_keys",
    )


def test_credential_key_type_and_curve_are_fixed() raises:
    var x = _rep("a", 43)
    var kp = "/auth/credential_keys/0"
    var rsa = '{"kty":"RSA","crv":"P-256","x":"' + x + '","y":"' + x + '"}'
    var lower = '{"kty":"ec","crv":"P-256","x":"' + x + '","y":"' + x + '"}'
    var p384 = '{"kty":"EC","crv":"P-384","x":"' + x + '","y":"' + x + '"}'
    var p256 = '{"kty":"EC","crv":"p-256","x":"' + x + '","y":"' + x + '"}'
    var num = '{"kty":1,"crv":"P-256","x":"' + x + '","y":"' + x + '"}'
    _refused(_rec(auth='{"credential_keys":[' + rsa + "]}"), _BAD, kp + "/kty")
    _refused(_rec(auth='{"credential_keys":[' + lower + "]}"), _BAD, kp + "/kty")
    _refused(_rec(auth='{"credential_keys":[' + num + "]}"), _BAD, kp + "/kty")
    _refused(_rec(auth='{"credential_keys":[' + p384 + "]}"), _BAD, kp + "/crv")
    _refused(_rec(auth='{"credential_keys":[' + p256 + "]}"), _BAD, kp + "/crv")


def test_credential_key_coordinates_are_43_base64url_characters() raises:
    var ok = _rep("a", 43)
    var kp = "/auth/credential_keys/0"
    _accepted(_rec(auth='{"credential_keys":[' + _key("A-_" + _rep("9", 40), ok) + "]}"))
    _refused(_rec(auth='{"credential_keys":[' + _key(_rep("a", 42), ok) + "]}"), _BAD, kp + "/x")
    _refused(_rec(auth='{"credential_keys":[' + _key(_rep("a", 44), ok) + "]}"), _BAD, kp + "/x")
    _refused(_rec(auth='{"credential_keys":[' + _key(_rep("a", 42) + "=", ok) + "]}"), _BAD, kp + "/x")
    _refused(_rec(auth='{"credential_keys":[' + _key(_rep("a", 42) + "+", ok) + "]}"), _BAD, kp + "/x")
    _refused(_rec(auth='{"credential_keys":[' + _key(ok, _rep("a", 42)) + "]}"), _BAD, kp + "/y")
    _refused(_rec(auth='{"credential_keys":[' + _key(ok, _rep("a", 44)) + "]}"), _BAD, kp + "/y")
    _refused(_rec(auth='{"credential_keys":[' + _key(ok, _rep("a", 42) + "=") + "]}"), _BAD, kp + "/y")
    _refused(_rec(auth='{"credential_keys":[' + _key(ok, _rep("a", 42) + "/") + "]}"), _BAD, kp + "/y")


def test_notification_kinds_hold_at_most_64() raises:
    _accepted(_rec(kinds="[]"))
    _accepted(_rec(kinds=_kinds(64)))
    _refused(_rec(kinds=_kinds(65)), _BAD, "/notification_kinds")


def test_settings_hold_at_most_64() raises:
    _accepted(_rec(settings="[]"))
    _accepted(_rec(settings=_settings(64)))
    _refused(_rec(settings=_settings(65)), _BAD, "/settings")


def test_owner_is_exactly_one_person_or_team() raises:
    _accepted(_rec(owner='{"team":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"}'))
    var both = '{"person":"' + "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90" + '","team":"' + "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90" + '"}'
    _refused(_rec(owner=both), _BAD, "/owner")
    _refused(_rec(owner="{}"), _BAD, "/owner")
    _refused(_rec(owner=_q("5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90")), _BAD, "/owner")
    _refused(_rec(owner="[]"), _BAD, "/owner")
    _refused(_rec(owner="null"), _BAD, "/owner")
    _refused(_rec(owner='{"person":"not-a-uuid"}'), _BAD, "/owner")
    _refused(_rec(owner='{"team":"' + "5B0C2F8E-3D4A-4C71-9E2B-7A1F6D3C8E90" + '"}'), _BAD, "/owner")
    _refused(_rec(owner='{"person":7}'), _BAD, "/owner")
    _refused(_rec(owner='{"person":"' + "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90" + '","extra":"x"}'), _BAD, "/owner")
    _refused(_rec(owner='{"admin":"' + "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90" + '"}'), _BAD, "/owner")


def test_a_body_over_the_document_limit_is_body_too_large() raises:
    var base = _rec(description='""').byte_length()
    var fill = RECORD_MAX_DOCUMENT_BYTES - base
    _refused(_rec(description=_q(_rep("a", fill))), _BAD, "/description")
    _refused(_rec(description=_q(_rep("a", fill + 1))), "body_too_large", "")
    _refused(_rep("x", RECORD_MAX_DOCUMENT_BYTES), "invalid_json", "")
    _refused(_rep("x", RECORD_MAX_DOCUMENT_BYTES + 1), "body_too_large", "")
    var r = _refusal(_rep("x", RECORD_MAX_DOCUMENT_BYTES + 1))
    assert_equal(r[2], "the body is over 262144 bytes")


def test_a_wrong_json_type_for_a_scalar_member_is_invalid_value() raises:
    _refused(_rec(name="7"), _BAD, "/name")
    _refused(_rec(environment_id="true"), _BAD, "/environment_id")
    _refused(_rec(organization_id="7"), _BAD, "/organization_id")
    _refused(_rec(display_name="[]"), _BAD, "/display_name")
    _refused(_rec(description="{}"), _BAD, "/description")
    _refused(_rec(url="null"), _BAD, "/url")
    _refused(_rec(health_url="null"), _BAD, "/health_url")
    _refused(_rec(status_url="7"), _BAD, "/status_url")
    _refused(_rec(auth='"x"'), _BAD, "/auth")
    _refused(_rec(auth='{"credential_keys":{}}'), _BAD, "/auth/credential_keys")
    _refused(_rec(auth='{"credential_keys":[7]}'), _BAD, "/auth/credential_keys/0")
    _refused(_rec(kinds="{}"), _BAD, "/notification_kinds")
    _refused(_rec(kinds="[7]"), _BAD, "/notification_kinds/0")
    _refused(_rec(settings='"x"'), _BAD, "/settings")
    _refused(_rec(settings="[null]"), _BAD, "/settings/0")
    _refused(_rec(kinds="[" + _kind("7") + "]"), _BAD, "/notification_kinds/0/name")
    _refused(
        _rec(kinds="[" + _kind(_q("k"), description="{}") + "]"),
        _BAD,
        "/notification_kinds/0/description",
    )
    _refused(_rec(settings="[" + _setting("7") + "]"), _BAD, "/settings/0/name")
    _refused(
        _rec(settings="[" + _setting(_q("s"), description="null") + "]"),
        _BAD,
        "/settings/0/description",
    )


def test_refusal_messages_name_the_limit_and_never_the_value() raises:
    assert_equal(
        _refusal(_rec(name=_q("a")))[2],
        "the member must be 2 to 40 characters long",
    )
    assert_equal(
        _refusal(_rec(name=_q("Ledger")))[2],
        "the name must be lowercase ASCII letters and digits, single `-` between them, starting with a letter",
    )
    assert_equal(
        _refusal(_rec(kinds="[" + _kind(_q("Bad_name")) + "]"))[2],
        "the name must be lowercase ASCII letters and digits, single `_` between them, starting with a letter",
    )
    assert_equal(
        _refusal(_rec(organization_id=_q("SECRETVALUE")))[2],
        "the member must be a hyphenated lowercase UUID",
    )
    assert_equal(
        _refusal(_rec(auth='{"credential_keys":[' + _keys(5) + "]}"))[2],
        "the array holds at most 4 items",
    )
    assert_equal(
        _refusal(_rec(settings=_settings(65)))[2],
        "the array holds at most 64 items",
    )
    assert_equal(
        _refusal(_rec(owner="{}"))[2],
        'the owner must be exactly one of {"person": UUID} or {"team": UUID}',
    )
    assert_equal(
        _refusal(_rec(settings="[" + _setting(_q("s"), required=_q("true")) + "]"))[2],
        "the member must be true or false",
    )


def test_organization_id_with_a_hyphen_moved_is_refused() raises:
    # 36 characters, but the first hyphen sits one place late.
    _refused(_rec(organization_id=_q("5b0c2f8e3-d4a-4c71-9e2b-7a1f6d3c8e90")), _BAD, "/organization_id")


def main() raises:
    test_the_valid_base_record_is_accepted()
    test_name_of_1_character_is_refused_and_2_accepted()
    test_name_of_40_characters_is_accepted_and_41_refused()
    test_name_grammar_is_lowercase_hyphen_joined()
    test_environment_id_of_1_is_refused_and_2_to_32_accepted()
    test_environment_id_grammar_is_lowercase_hyphen_joined()
    test_organization_id_must_be_a_lowercase_hyphenated_uuid()
    test_display_name_of_64_code_points_is_accepted_and_65_refused()
    test_display_name_counts_code_points_not_bytes()
    test_description_of_0_is_accepted_and_501_refused()
    test_description_counts_code_points_not_bytes()
    test_kind_name_of_0_is_refused_and_1_to_63_accepted()
    test_kind_name_grammar_is_lowercase_underscore_joined()
    test_kind_description_of_1_to_200_is_accepted_and_0_and_201_refused()
    test_default_severity_is_one_of_the_four_values()
    test_setting_name_of_0_is_refused_and_1_to_64_accepted()
    test_setting_name_grammar_is_lowercase_underscore_joined()
    test_setting_description_of_1_to_200_is_accepted_and_0_and_201_refused()
    test_setting_type_is_one_of_the_values_without_secret_ref()
    test_setting_required_must_be_a_boolean()
    test_credential_keys_hold_at_most_4()
    test_credential_key_type_and_curve_are_fixed()
    test_credential_key_coordinates_are_43_base64url_characters()
    test_notification_kinds_hold_at_most_64()
    test_settings_hold_at_most_64()
    test_owner_is_exactly_one_person_or_team()
    test_a_body_over_the_document_limit_is_body_too_large()
    test_a_wrong_json_type_for_a_scalar_member_is_invalid_value()
    test_refusal_messages_name_the_limit_and_never_the_value()
    test_organization_id_with_a_hyphen_moved_is_refused()
    print("PASS app_record test_field_limits")
