# =============================================================================
# test_rules_beyond_schema -- the rules that run after the schema.
# =============================================================================
#
# What it holds, for `parse_record` over a record that passed the schema:
#   * `duplicate_entry`: two notification kinds, or two settings, with one name
#     are refused at the second one's `name`, not at the first;
#   * `reserved_kind`: a kind named `health` is refused at its `name`;
#   * `reserved_setting`: every name of the framework library's flags and of
#     `http_auth` is refused at the setting's `name`, whatever its type, and a
#     name that only resembles one is accepted;
#   * `secret_setting_not_ref`: a setting with a secret-looking name whose type
#     is not `secret_ref` is refused at its `type`; a `secret_ref` whose name
#     does not end in `_ref` is refused at its `name`;
#   * `pointer_only_field`: a record without `auth` that declares kinds is
#     refused at `/notification_kinds`; without kinds, or with `auth` (even
#     with no credential keys), it passes;
#   * the order of the rules: text, duplicate_entry, reserved_kind,
#     reserved_setting, secret_setting_not_ref, pointer_only_field. A body that
#     breaks two rules gets the earlier rule's refusal.
# Every case changes one thing in a valid record, and every refusal is asserted
# by exact code and exact field pointer.
# =============================================================================

from std.testing import assert_equal, assert_true

from app_record import (
    DUPLICATE_ENTRY,
    INVALID_VALUE,
    POINTER_ONLY_FIELD,
    RESERVED_KIND,
    RESERVED_SETTING,
    SECRET_SETTING_NOT_REF,
    parse_record,
)


comptime _HEAD = (
    '{"name":"ledger","environment_id":"demo",'
    '"organization_id":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90",'
    '"display_name":"Ledger","description":"'
)
comptime _AFTER_DESCRIPTION = (
    '","url":"https://ledger.demo.example/",'
    '"owner":{"person":"0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"}'
)
comptime _AUTH_WITH_KEY = (
    ',"auth":{"credential_keys":[{"kty":"EC","crv":"P-256",'
    '"x":"f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU",'
    '"y":"x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0"}]}'
)
comptime _AUTH_NO_KEYS = ',"auth":{"credential_keys":[]}'
comptime _TAIL_BEFORE_SETTINGS = (
    ',"health_url":"https://ledger.demo.example/healthz",'
    '"status_url":"https://ledger.demo.example/status"'
)
comptime _DESCRIPTION = "Expense reports and approvals."


def _kind(name: String, description: String = "A nightly export did not finish.") -> String:
    return (
        String('{"name":"')
        + name
        + '","default_severity":"error","description":"'
        + description
        + '"}'
    )


def _setting(name: String, type: String) -> String:
    return (
        String('{"name":"')
        + name
        + '","type":"'
        + type
        + '","required":true,"description":"A setting of the app."}'
    )


def _list(items: List[String]) -> String:
    var out = String("[")
    for i in range(len(items)):
        if i > 0:
            out += ","
        out += items[i]
    return out + "]"


def _record(
    auth: String, kinds: List[String], settings: List[String], description: String = _DESCRIPTION
) -> String:
    return (
        String(_HEAD)
        + description
        + _AFTER_DESCRIPTION
        + auth
        + ',"notification_kinds":'
        + _list(kinds)
        + _TAIL_BEFORE_SETTINGS
        + ',"settings":'
        + _list(settings)
        + "}"
    )


def _kinds(*names: String) -> List[String]:
    var out = List[String]()
    for n in names:
        out.append(_kind(n.copy()))
    return out^


def _one(item: String) -> List[String]:
    var out = List[String]()
    out.append(item)
    return out^


def _settings(*items: String) -> List[String]:
    var out = List[String]()
    for s in items:
        out.append(s.copy())
    return out^


struct _Refusal(Copyable, Movable):
    var code: String
    var field: String
    var message: String

    def __init__(out self, var code: String, var field: String, var message: String):
        self.code = code^
        self.field = field^
        self.message = message^


def _refusal(text: String) raises -> _Refusal:
    var code = String("")
    var field = String("")
    var message = String("")
    var refused = False
    try:
        _ = parse_record(text)
    except e:
        refused = True
        code = e.code.copy()
        field = e.field.copy()
        message = e.message.copy()
    if not refused:
        raise Error("the record was accepted")
    return _Refusal(code^, field^, message^)


def _expect(text: String, code: StaticString, field: String) raises:
    var r = _refusal(text)
    assert_equal(r.code, String(code))
    assert_equal(r.field, field)


def _accepts(text: String) raises:
    _ = parse_record(text)


def _with_settings(settings: List[String]) -> String:
    return _record(_AUTH_WITH_KEY, List[String](), settings)


def _name_only(n: Int) -> String:
    # A kind or setting name that differs per index: `n` letters from a to z.
    var s = String("")
    var v = n
    s += chr(ord("a") + v % 26)
    s += chr(ord("a") + (v // 26) % 26)
    return s


def test_the_valid_base_record_is_accepted() raises:
    _accepts(_record(_AUTH_WITH_KEY, _kinds("export_failed"), _settings(_setting("page_size", "integer"))))
    _accepts(_record(_AUTH_WITH_KEY, List[String](), List[String]()))


def test_two_kinds_with_one_name_are_refused_at_the_second() raises:
    _expect(
        _record(_AUTH_WITH_KEY, _kinds("export_failed", "export_failed"), List[String]()),
        DUPLICATE_ENTRY,
        "/notification_kinds/1/name",
    )


def test_a_repeated_kind_name_is_refused_at_the_repeat_not_the_neighbour() raises:
    _expect(
        _record(_AUTH_WITH_KEY, _kinds("alpha", "beta", "alpha"), List[String]()),
        DUPLICATE_ENTRY,
        "/notification_kinds/2/name",
    )
    _expect(
        _record(_AUTH_WITH_KEY, _kinds("alpha", "beta", "beta"), List[String]()),
        DUPLICATE_ENTRY,
        "/notification_kinds/2/name",
    )


def test_two_settings_with_one_name_are_refused_at_the_second() raises:
    _expect(
        _with_settings(_settings(_setting("page_size", "integer"), _setting("page_size", "string"))),
        DUPLICATE_ENTRY,
        "/settings/1/name",
    )


def test_settings_zero_and_two_sharing_a_name_are_refused_at_two() raises:
    _expect(
        _with_settings(
            _settings(
                _setting("page_size", "integer"),
                _setting("timeout", "duration"),
                _setting("page_size", "integer"),
            )
        ),
        DUPLICATE_ENTRY,
        "/settings/2/name",
    )


def test_a_kind_and_a_setting_may_share_a_name() raises:
    _accepts(
        _record(_AUTH_WITH_KEY, _kinds("shared_name"), _settings(_setting("shared_name", "string")))
    )


def test_the_duplicate_message_names_the_pointer_and_no_value() raises:
    var r = _refusal(_record(_AUTH_WITH_KEY, _kinds("a", "a"), List[String]()))
    assert_equal(r.message, "two notification kinds have this name")
    var s = _refusal(_with_settings(_settings(_setting("page_size", "string"), _setting("page_size", "string"))))
    assert_equal(s.message, "two settings have this name")


def test_a_kind_named_health_is_refused_at_its_name() raises:
    _expect(
        _record(_AUTH_WITH_KEY, _kinds("health"), List[String]()),
        RESERVED_KIND,
        "/notification_kinds/0/name",
    )
    _expect(
        _record(_AUTH_WITH_KEY, _kinds("export_failed", "health"), List[String]()),
        RESERVED_KIND,
        "/notification_kinds/1/name",
    )
    var r = _refusal(_record(_AUTH_WITH_KEY, _kinds("health"), List[String]()))
    assert_equal(r.message, "the kind name health is the registry's")


def test_kind_names_near_health_are_accepted() raises:
    _accepts(_record(_AUTH_WITH_KEY, _kinds("healthy", "health_check", "heal"), List[String]()))


def test_every_reserved_setting_name_is_refused_at_its_name() raises:
    var names = List[String]()
    names.append("issuer_url")
    names.append("registry_url")
    names.append("notifications_url")
    names.append("relay_url")
    names.append("app_id")
    names.append("credential_key_ref")
    names.append("help")
    names.append("version")
    names.append("issuer")
    names.append("audience")
    names.append("jwks_url")
    names.append("jwks_alg")
    names.append("accept_typ")
    names.append("max_ttl")
    names.append("trust_anchor")
    names.append("copy_claim")
    names.append("leeway_s")
    names.append("jwks_max_stale")
    assert_equal(len(names), 18)
    for i in range(len(names)):
        var r = _refusal(_with_settings(_settings(_setting(names[i], "string"))))
        assert_equal(r.code, String(RESERVED_SETTING))
        assert_equal(r.field, "/settings/0/name")
        assert_equal(
            r.message, "the setting is named after a flag the framework library owns"
        )


def test_a_reserved_setting_name_is_refused_in_a_later_position() raises:
    _expect(
        _with_settings(_settings(_setting("page_size", "integer"), _setting("help", "boolean"))),
        RESERVED_SETTING,
        "/settings/1/name",
    )


def test_a_reserved_setting_name_is_refused_whatever_its_type() raises:
    var types = List[String]()
    types.append("string")
    types.append("integer")
    types.append("boolean")
    types.append("duration")
    types.append("url")
    for i in range(len(types)):
        _expect(
            _with_settings(_settings(_setting("audience", types[i]))),
            RESERVED_SETTING,
            "/settings/0/name",
        )


def test_credential_key_ref_is_reserved_though_it_is_a_valid_secret_ref_name() raises:
    _expect(
        _with_settings(_settings(_setting("credential_key_ref", "secret_ref"))),
        RESERVED_SETTING,
        "/settings/0/name",
    )


def test_names_near_a_reserved_setting_are_accepted() raises:
    _accepts(_with_settings(_settings(_setting("issuer_urls", "url"))))
    _accepts(_with_settings(_settings(_setting("app", "string"))))
    _accepts(_with_settings(_settings(_setting("app_ids", "string"))))
    _accepts(_with_settings(_settings(_setting("my_help", "string"))))
    _accepts(_with_settings(_settings(_setting("versions", "string"))))
    _accepts(_with_settings(_settings(_setting("max_ttl_s", "duration"))))


def test_a_secret_looking_setting_that_is_not_a_secret_ref_is_refused_at_its_type() raises:
    var names = List[String]()
    names.append("password")
    names.append("db_password")
    names.append("api_key")
    names.append("client_secret")
    names.append("private_key")
    names.append("access_key")
    names.append("auth_token")
    names.append("apikey")
    names.append("passphrase")
    names.append("credentials")
    names.append("token_ref")
    for i in range(len(names)):
        var r = _refusal(_with_settings(_settings(_setting(names[i], "string"))))
        assert_equal(r.code, String(SECRET_SETTING_NOT_REF))
        assert_equal(r.field, "/settings/0/type")
        assert_equal(r.message, "a setting with a secret-looking name must be a secret_ref")


def test_a_secret_looking_setting_of_any_other_type_is_refused_at_its_type() raises:
    var types = List[String]()
    types.append("integer")
    types.append("boolean")
    types.append("duration")
    types.append("url")
    for i in range(len(types)):
        _expect(
            _with_settings(_settings(_setting("login_password", types[i]))),
            SECRET_SETTING_NOT_REF,
            "/settings/0/type",
        )


def test_the_type_pointer_carries_the_index_of_the_setting() raises:
    _expect(
        _with_settings(
            _settings(
                _setting("page_size", "integer"),
                _setting("timeout", "duration"),
                _setting("db_password", "string"),
            )
        ),
        SECRET_SETTING_NOT_REF,
        "/settings/2/type",
    )


def test_a_secret_ref_without_the_ref_suffix_is_refused_at_its_name() raises:
    var names = List[String]()
    names.append("database_password")
    names.append("signing_key")
    names.append("ref")
    names.append("xref")
    names.append("ref_value")
    names.append("my_refs")
    for i in range(len(names)):
        var r = _refusal(_with_settings(_settings(_setting(names[i], "secret_ref"))))
        assert_equal(r.code, String(SECRET_SETTING_NOT_REF))
        assert_equal(r.field, "/settings/0/name")
        assert_equal(r.message, "a secret_ref setting's name must end in _ref")


def test_a_secret_ref_ending_in_ref_is_accepted() raises:
    _accepts(_with_settings(_settings(_setting("database_password_ref", "secret_ref"))))
    _accepts(_with_settings(_settings(_setting("signing_key_ref", "secret_ref"))))
    _accepts(_with_settings(_settings(_setting("a_ref", "secret_ref"))))
    _accepts(_with_settings(_settings(_setting("db_ref", "secret_ref"))))


def test_names_the_secret_list_does_not_hold_may_have_any_type() raises:
    _accepts(_with_settings(_settings(_setting("max_tokens", "integer"))))
    _accepts(_with_settings(_settings(_setting("tokenizer", "string"))))
    _accepts(_with_settings(_settings(_setting("secretary", "string"))))
    _accepts(_with_settings(_settings(_setting("key", "string"))))
    _accepts(_with_settings(_settings(_setting("api_url", "url"))))


def test_the_first_offending_setting_in_document_order_is_the_one_named() raises:
    _expect(
        _with_settings(
            _settings(_setting("a_secret", "secret_ref"), _setting("db_password", "string"))
        ),
        SECRET_SETTING_NOT_REF,
        "/settings/0/name",
    )
    _expect(
        _with_settings(
            _settings(_setting("db_password", "string"), _setting("a_secret", "secret_ref"))
        ),
        SECRET_SETTING_NOT_REF,
        "/settings/0/type",
    )


def test_a_record_without_auth_that_declares_a_kind_is_refused() raises:
    var r = _refusal(_record("", _kinds("export_failed"), List[String]()))
    assert_equal(r.code, String(POINTER_ONLY_FIELD))
    assert_equal(r.field, "/notification_kinds")
    assert_equal(r.message, "a record without auth declares no notification kinds")
    _expect(_record("", _kinds("one", "two"), List[String]()), POINTER_ONLY_FIELD, "/notification_kinds")


def test_a_record_without_auth_and_without_kinds_is_accepted() raises:
    var rec = parse_record(_record("", List[String](), _settings(_setting("page_size", "integer"))))
    assert_true(rec.is_pointer_only())
    assert_equal(len(rec.notification_kinds), 0)


def test_a_record_with_auth_but_no_credential_keys_may_declare_kinds() raises:
    var rec = parse_record(_record(_AUTH_NO_KEYS, _kinds("export_failed"), List[String]()))
    assert_true(not rec.is_pointer_only())
    assert_equal(len(rec.notification_kinds), 1)


def test_a_text_fault_beats_a_duplicate_kind() raises:
    _expect(
        _record(_AUTH_WITH_KEY, _kinds("a", "a"), List[String](), description=" leading space"),
        INVALID_VALUE,
        "/description",
    )
    var bad = List[String]()
    bad.append(_kind("a", "ends with space "))
    bad.append(_kind("a"))
    _expect(
        _record(_AUTH_WITH_KEY, bad, List[String]()),
        INVALID_VALUE,
        "/notification_kinds/0/description",
    )


def test_a_text_fault_in_a_setting_beats_a_duplicate_setting() raises:
    var bad = String('{"name":"page_size","type":"string","required":true,"description":" x"}')
    _expect(
        _with_settings(_settings(_setting("page_size", "string"), bad, _setting("page_size", "string"))),
        INVALID_VALUE,
        "/settings/1/description",
    )


def test_a_duplicate_kind_beats_the_reserved_kind() raises:
    _expect(
        _record(_AUTH_WITH_KEY, _kinds("health", "health"), List[String]()),
        DUPLICATE_ENTRY,
        "/notification_kinds/1/name",
    )


def test_a_duplicate_setting_beats_the_reserved_kind() raises:
    _expect(
        _record(
            _AUTH_WITH_KEY,
            _kinds("health"),
            _settings(_setting("page_size", "string"), _setting("page_size", "string")),
        ),
        DUPLICATE_ENTRY,
        "/settings/1/name",
    )


def test_a_reserved_kind_beats_a_reserved_setting() raises:
    _expect(
        _record(_AUTH_WITH_KEY, _kinds("health"), _settings(_setting("help", "string"))),
        RESERVED_KIND,
        "/notification_kinds/0/name",
    )


def test_a_reserved_setting_beats_an_earlier_secret_setting_fault() raises:
    _expect(
        _with_settings(_settings(_setting("db_password", "string"), _setting("help", "string"))),
        RESERVED_SETTING,
        "/settings/1/name",
    )
    _expect(
        _with_settings(_settings(_setting("signing_key", "secret_ref"), _setting("version", "string"))),
        RESERVED_SETTING,
        "/settings/1/name",
    )


def test_a_secret_setting_fault_beats_pointer_only() raises:
    _expect(
        _record("", _kinds("export_failed"), _settings(_setting("db_password", "string"))),
        SECRET_SETTING_NOT_REF,
        "/settings/0/type",
    )
    _expect(
        _record("", _kinds("export_failed"), _settings(_setting("signing_key", "secret_ref"))),
        SECRET_SETTING_NOT_REF,
        "/settings/0/name",
    )


def test_a_reserved_kind_beats_pointer_only() raises:
    _expect(_record("", _kinds("health"), List[String]()), RESERVED_KIND, "/notification_kinds/0/name")


def test_a_duplicate_kind_beats_pointer_only() raises:
    _expect(
        _record("", _kinds("a", "a"), List[String]()),
        DUPLICATE_ENTRY,
        "/notification_kinds/1/name",
    )


def test_a_text_fault_beats_pointer_only() raises:
    _expect(
        _record("", _kinds("a"), List[String](), description="trailing space "),
        INVALID_VALUE,
        "/description",
    )


def test_the_full_array_limits_leave_the_rules_working() raises:
    # 64 distinct kinds pass; a 65th that repeats the first is refused at 64.
    var kinds = List[String]()
    for i in range(64):
        kinds.append(_kind("k" + _name_only(i)))
    _accepts(_record(_AUTH_WITH_KEY, kinds, List[String]()))
    var settings = List[String]()
    for i in range(64):
        settings.append(_setting("s" + _name_only(i), "string"))
    _accepts(_with_settings(settings))
    var last = List[String]()
    for i in range(63):
        last.append(_setting("s" + _name_only(i), "string"))
    last.append(_setting("s" + _name_only(0), "string"))
    _expect(_with_settings(last), DUPLICATE_ENTRY, "/settings/63/name")


def main() raises:
    test_the_valid_base_record_is_accepted()
    test_two_kinds_with_one_name_are_refused_at_the_second()
    test_a_repeated_kind_name_is_refused_at_the_repeat_not_the_neighbour()
    test_two_settings_with_one_name_are_refused_at_the_second()
    test_settings_zero_and_two_sharing_a_name_are_refused_at_two()
    test_a_kind_and_a_setting_may_share_a_name()
    test_the_duplicate_message_names_the_pointer_and_no_value()
    test_a_kind_named_health_is_refused_at_its_name()
    test_kind_names_near_health_are_accepted()
    test_every_reserved_setting_name_is_refused_at_its_name()
    test_a_reserved_setting_name_is_refused_in_a_later_position()
    test_a_reserved_setting_name_is_refused_whatever_its_type()
    test_credential_key_ref_is_reserved_though_it_is_a_valid_secret_ref_name()
    test_names_near_a_reserved_setting_are_accepted()
    test_a_secret_looking_setting_that_is_not_a_secret_ref_is_refused_at_its_type()
    test_a_secret_looking_setting_of_any_other_type_is_refused_at_its_type()
    test_the_type_pointer_carries_the_index_of_the_setting()
    test_a_secret_ref_without_the_ref_suffix_is_refused_at_its_name()
    test_a_secret_ref_ending_in_ref_is_accepted()
    test_names_the_secret_list_does_not_hold_may_have_any_type()
    test_the_first_offending_setting_in_document_order_is_the_one_named()
    test_a_record_without_auth_that_declares_a_kind_is_refused()
    test_a_record_without_auth_and_without_kinds_is_accepted()
    test_a_record_with_auth_but_no_credential_keys_may_declare_kinds()
    test_a_text_fault_beats_a_duplicate_kind()
    test_a_text_fault_in_a_setting_beats_a_duplicate_setting()
    test_a_duplicate_kind_beats_the_reserved_kind()
    test_a_duplicate_setting_beats_the_reserved_kind()
    test_a_reserved_kind_beats_a_reserved_setting()
    test_a_reserved_setting_beats_an_earlier_secret_setting_fault()
    test_a_secret_setting_fault_beats_pointer_only()
    test_a_reserved_kind_beats_pointer_only()
    test_a_duplicate_kind_beats_pointer_only()
    test_a_text_fault_beats_pointer_only()
    test_the_full_array_limits_leave_the_rules_working()
    print("PASS app_record test_rules_beyond_schema")
