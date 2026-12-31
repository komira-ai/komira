# =============================================================================
# test_round_trip.mojo -- a valid record renders to its canonical compact form
#   and parses back to the same record.
# =============================================================================
#
# Holds: the spec's full record and its pointer-only record parse and render
# to the same bytes; members sent in any order and with white space render in
# the canonical order; parse(render(r)) equals r; a team owner renders
# {"team": ...}; a line feed, a quote, a backslash and non-ASCII NFC text are
# written as `write_json_string` writes them and read back unchanged;
# `check_record` accepts a record built in code and refuses an invalid one
# with the code and field `parse_record` gives; `is_pointer_only` follows the
# presence of `auth`.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from app_record import (
    AppRecord,
    Auth,
    CredentialKey,
    NotificationKind,
    Owner,
    RecordError,
    SettingDeclaration,
    check_record,
    parse_record,
    render_record,
)

comptime _ORG = "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"
comptime _PERSON = "0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"
comptime _X = "f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU"
comptime _Y = "x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0"

# The spec's full record in its canonical form: two kinds, five settings.
comptime _FULL = (
    '{"name":"ledger","environment_id":"demo",'
    '"organization_id":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90",'
    '"display_name":"Ledger","description":"Expense reports and approvals.",'
    '"url":"https://ledger.demo.example/",'
    '"owner":{"person":"0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"},'
    '"auth":{"credential_keys":[{"kty":"EC","crv":"P-256",'
    '"x":"f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU",'
    '"y":"x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0"}]},'
    '"notification_kinds":['
    '{"name":"export_failed","default_severity":"error",'
    '"description":"A nightly export did not finish."},'
    '{"name":"approval_overdue","default_severity":"warning",'
    '"description":"A report waited over five days."}],'
    '"health_url":"https://ledger.demo.example/healthz",'
    '"status_url":"https://ledger.demo.example/status",'
    '"settings":['
    '{"name":"listen","type":"string","required":true,'
    '"description":"The address and port the app serves on."},'
    '{"name":"database_url","type":"url","required":true,'
    '"description":"The Postgres database, without a password."},'
    '{"name":"database_password_ref","type":"secret_ref","required":true,'
    '"description":"The database password in the secret store."},'
    '{"name":"object_store_url","type":"url","required":true,'
    '"description":"Where exports are written."},'
    '{"name":"jobs_url","type":"url","required":false,'
    '"description":"The job service; nightly exports are off without it."}]}'
)

# The spec's pointer-only record in its canonical form.
comptime _POINTER_ONLY = (
    '{"name":"docs","environment_id":"demo",'
    '"organization_id":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90",'
    '"display_name":"Docs","description":"The product documentation site.",'
    '"url":"https://docs.demo.example/",'
    '"owner":{"team":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"},'
    '"notification_kinds":[],'
    '"health_url":"https://docs.demo.example/","settings":[]}'
)


def _small(display_name: String, description: String) -> String:
    # A valid pointer-only record whose two text members are the given JSON
    # string contents (already escaped, without the quotes).
    return (
        String('{"name":"docs","environment_id":"demo","organization_id":"')
        + _ORG
        + '","display_name":"'
        + display_name
        + '","description":"'
        + description
        + '","url":"https://docs.demo.example/","owner":{"team":"'
        + _ORG
        + '"},"notification_kinds":[],"health_url":"https://docs.demo.example/",'
        + '"settings":[]}'
    )


def _repeat(s: String, n: Int) -> String:
    var out = String("")
    for _ in range(n):
        out += s
    return out


def _refusal(text: String) raises -> RecordError:
    try:
        _ = parse_record(text)
    except e:
        return e.copy()
    raise Error("the record was accepted")


def _check_refusal(record: AppRecord) raises -> RecordError:
    try:
        check_record(record)
    except e:
        return e.copy()
    raise Error("the record was accepted")


def _built() -> AppRecord:
    # The spec's full record, built in code, with one kind and one setting.
    var keys = List[CredentialKey]()
    keys.append(CredentialKey(x=String(_X), y=String(_Y)))
    var kinds = List[NotificationKind]()
    kinds.append(
        NotificationKind(
            name=String("export_failed"),
            default_severity=String("error"),
            description=String("A nightly export did not finish."),
        )
    )
    var settings = List[SettingDeclaration]()
    settings.append(
        SettingDeclaration(
            name=String("database_password_ref"),
            type=String("secret_ref"),
            required=True,
            description=String("The database password in the secret store."),
        )
    )
    return AppRecord(
        name=String("ledger"),
        environment_id=String("demo"),
        organization_id=String(_ORG),
        display_name=String("Ledger"),
        description=String("Expense reports and approvals."),
        url=String("https://ledger.demo.example/"),
        owner=Owner.person(String(_PERSON)),
        auth=Optional[Auth](Auth(credential_keys=keys^)),
        notification_kinds=kinds^,
        health_url=String("https://ledger.demo.example/healthz"),
        status_url=Optional[String](String("https://ledger.demo.example/status")),
        settings=settings^,
    )


comptime _BUILT_TEXT = (
    '{"name":"ledger","environment_id":"demo",'
    '"organization_id":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90",'
    '"display_name":"Ledger","description":"Expense reports and approvals.",'
    '"url":"https://ledger.demo.example/",'
    '"owner":{"person":"0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"},'
    '"auth":{"credential_keys":[{"kty":"EC","crv":"P-256",'
    '"x":"f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU",'
    '"y":"x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0"}]},'
    '"notification_kinds":[{"name":"export_failed","default_severity":"error",'
    '"description":"A nightly export did not finish."}],'
    '"health_url":"https://ledger.demo.example/healthz",'
    '"status_url":"https://ledger.demo.example/status",'
    '"settings":[{"name":"database_password_ref","type":"secret_ref",'
    '"required":true,"description":"The database password in the secret store."}]}'
)


def test_full_record_with_all_settings_and_both_kinds_renders_to_its_own_bytes() raises:
    var r = parse_record(String(_FULL))
    assert_equal(render_record(r), String(_FULL))
    assert_equal(len(r.notification_kinds), 2)
    assert_equal(len(r.settings), 5)
    assert_equal(r.notification_kinds[1].name, "approval_overdue")
    assert_equal(r.notification_kinds[1].default_severity, "warning")
    assert_equal(r.settings[4].name, "jobs_url")
    assert_false(r.settings[4].required)
    assert_true(r.settings[0].required)
    assert_true(Bool(r.status_url))
    assert_equal(r.status_url.value(), "https://ledger.demo.example/status")


def test_pointer_only_record_renders_without_auth_and_without_status_url() raises:
    var r = parse_record(String(_POINTER_ONLY))
    assert_equal(render_record(r), String(_POINTER_ONLY))
    assert_false(Bool(r.auth))
    assert_false(Bool(r.status_url))
    assert_true(r.owner.is_team)
    assert_equal(r.owner.id, _ORG)


def test_members_in_another_order_with_white_space_render_in_canonical_order() raises:
    var shuffled = (
        String(' \n{ "settings" : [ ] ,\n\t"health_url":"https://docs.demo.example/",')
        + '"notification_kinds" : [] , "owner" : { "team" : "'
        + _ORG
        + '" } ,\r\n "url":"https://docs.demo.example/" , "description":"The product documentation site.",'
        + '"display_name":"Docs","organization_id":"'
        + _ORG
        + '","environment_id":"demo","name":"docs" }\n '
    )
    var r = parse_record(shuffled)
    assert_equal(render_record(r), String(_POINTER_ONLY))


def test_status_url_and_auth_sent_early_render_in_canonical_place() raises:
    var shuffled = (
        String('{"status_url":"https://ledger.demo.example/status",')
        + '"auth":{"credential_keys":[{"y":"'
        + _Y
        + '","x":"'
        + _X
        + '","crv":"P-256","kty":"EC"}]},'
        + '"settings":[{"description":"The database password in the secret store.",'
        + '"required":true,"type":"secret_ref","name":"database_password_ref"}],'
        + '"health_url":"https://ledger.demo.example/healthz",'
        + '"notification_kinds":[{"description":"A nightly export did not finish.",'
        + '"default_severity":"error","name":"export_failed"}],'
        + '"owner":{"person":"'
        + _PERSON
        + '"},"url":"https://ledger.demo.example/",'
        + '"description":"Expense reports and approvals.","display_name":"Ledger",'
        + '"organization_id":"'
        + _ORG
        + '","environment_id":"demo","name":"ledger"}'
    )
    assert_equal(render_record(parse_record(shuffled)), String(_BUILT_TEXT))


def test_parse_of_render_is_the_same_record() raises:
    var full = parse_record(String(_FULL))
    assert_true(parse_record(render_record(full)) == full)
    var pointer_only = parse_record(String(_POINTER_ONLY))
    assert_true(parse_record(render_record(pointer_only)) == pointer_only)
    assert_false(full == pointer_only)


def test_team_owner_renders_as_a_team_member() raises:
    var r = parse_record(String(_POINTER_ONLY))
    assert_true(r.owner.is_team)
    assert_true(render_record(r).find('"owner":{"team":"' + _ORG + '"}').or_else(-1) >= 0)
    assert_true(render_record(r).find('"person"').or_else(-1) < 0)
    r.owner = Owner.person(String(_PERSON))
    assert_true(render_record(r).find('"owner":{"person":"' + _PERSON + '"}').or_else(-1) >= 0)
    assert_true(render_record(r).find('"team"').or_else(-1) < 0)


def test_description_with_a_line_feed_renders_as_backslash_n_and_round_trips() raises:
    var text = _small("Docs", "First line.\\nSecond line.")
    var r = parse_record(text)
    assert_equal(r.description, "First line.\nSecond line.")
    assert_equal(r.description.byte_length(), 24)
    assert_equal(render_record(r), text)
    assert_true(render_record(r).find("\n").or_else(-1) < 0)
    assert_true(parse_record(render_record(r)) == r)


def test_non_ascii_nfc_text_round_trips_unescaped() raises:
    var text = _small("Café — Grüße", "한국어 앱, 日本語, naïve résumé")
    var r = parse_record(text)
    assert_equal(r.display_name, "Café — Grüße")
    assert_equal(r.description, "한국어 앱, 日本語, naïve résumé")
    assert_equal(render_record(r), text)
    assert_true(parse_record(render_record(r)) == r)


def test_unicode_escape_in_input_renders_as_the_utf8_character() raises:
    var r = parse_record(_small("Caf\\u00e9", "Gr\\u00fc\\u00dfe"))
    assert_equal(r.display_name, "Café")
    assert_equal(render_record(r), _small("Café", "Grüße"))


def test_quote_and_backslash_in_a_description_are_escaped_and_round_trip() raises:
    var text = _small("Docs", 'Say \\"hi\\" in C:\\\\temp and a/b.')
    var r = parse_record(text)
    assert_equal(r.description, 'Say "hi" in C:\\temp and a/b.')
    assert_equal(render_record(r), text)
    assert_true(parse_record(render_record(r)) == r)


def test_description_and_display_name_at_their_limits_round_trip() raises:
    var text = _small(_repeat("d", 64), _repeat("é", 500))
    var r = parse_record(text)
    assert_equal(render_record(r), text)
    assert_equal(r.description.byte_length(), 1000)
    assert_true(parse_record(render_record(r)) == r)
    assert_equal(_refusal(_small(_repeat("d", 65), "x")).code, "invalid_value")
    assert_equal(_refusal(_small("d", _repeat("é", 501))).field, "/description")


def test_empty_description_round_trips() raises:
    var text = _small("Docs", "")
    var r = parse_record(text)
    assert_equal(r.description, "")
    assert_equal(render_record(r), text)


def test_check_record_accepts_a_record_built_in_code_and_renders_it() raises:
    var r = _built()
    check_record(r)
    assert_equal(render_record(r), String(_BUILT_TEXT))
    assert_true(parse_record(render_record(r)) == r)
    assert_false(r.is_pointer_only())


def test_check_record_accepts_a_built_record_with_no_credential_keys() raises:
    var r = _built()
    r.auth = Optional[Auth](Auth(credential_keys=List[CredentialKey]()))
    check_record(r)
    assert_true(render_record(r).find('"auth":{"credential_keys":[]}').or_else(-1) >= 0)
    assert_false(r.is_pointer_only())


def test_check_record_refuses_a_display_name_of_65_characters_like_parse_record() raises:
    var r = _built()
    r.display_name = _repeat("n", 65)
    var from_check = _check_refusal(r)
    assert_equal(from_check.code, "invalid_value")
    assert_equal(from_check.field, "/display_name")
    var from_parse = _refusal(render_record(r))
    assert_equal(from_parse.code, from_check.code)
    assert_equal(from_parse.field, from_check.field)
    assert_equal(from_parse.message, from_check.message)
    r.display_name = _repeat("n", 64)
    check_record(r)


def test_check_record_refuses_kinds_on_a_record_without_auth_like_parse_record() raises:
    var r = _built()
    r.auth = Optional[Auth]()
    var from_check = _check_refusal(r)
    assert_equal(from_check.code, "pointer_only_field")
    assert_equal(from_check.field, "/notification_kinds")
    var from_parse = _refusal(render_record(r))
    assert_equal(from_parse.code, from_check.code)
    assert_equal(from_parse.field, from_check.field)


def test_check_record_refuses_a_setting_name_outside_the_name_grammar() raises:
    var r = _built()
    r.settings[0].name = String("Bad Name")
    var from_check = _check_refusal(r)
    assert_equal(from_check.code, "invalid_value")
    assert_equal(from_check.field, "/settings/0/name")


def test_is_pointer_only_is_true_without_auth_and_false_with_it() raises:
    assert_true(parse_record(String(_POINTER_ONLY)).is_pointer_only())
    assert_false(parse_record(String(_FULL)).is_pointer_only())
    var r = _built()
    assert_false(r.is_pointer_only())
    r.auth = Optional[Auth]()
    assert_true(r.is_pointer_only())


def test_records_that_differ_in_status_url_or_auth_are_not_equal() raises:
    var a = _built()
    var b = _built()
    assert_true(a == b)
    b.status_url = Optional[String]()
    assert_false(a == b)
    b = _built()
    b.status_url = Optional[String](String("https://ledger.demo.example/other"))
    assert_false(a == b)
    b = _built()
    b.auth = Optional[Auth]()
    assert_false(a == b)
    b = _built()
    b.owner = Owner.team(String(_PERSON))
    assert_false(a == b)


def test_two_credential_keys_render_in_order_and_round_trip() raises:
    var second = '{"kty":"EC","crv":"P-256","x":"' + _repeat("a", 43) + '","y":"' + _repeat("b", 43) + '"}'
    var text = String(_FULL).replace('a0"}]},', 'a0"},' + second + ']},')
    var r = parse_record(text)
    assert_equal(len(r.auth.value().credential_keys), 2)
    assert_equal(r.auth.value().credential_keys[1].x, _repeat("a", 43))
    assert_equal(render_record(r), text)


def test_records_that_differ_only_in_a_credential_key_are_not_equal() raises:
    var a = parse_record(String(_FULL))
    var b = parse_record(String(_FULL).replace(String(_X), _repeat("c", 43)))
    assert_true(Bool(a.auth) and Bool(b.auth))
    assert_false(a == b)
    assert_true(a == parse_record(String(_FULL)))


def main() raises:
    test_full_record_with_all_settings_and_both_kinds_renders_to_its_own_bytes()
    test_pointer_only_record_renders_without_auth_and_without_status_url()
    test_members_in_another_order_with_white_space_render_in_canonical_order()
    test_status_url_and_auth_sent_early_render_in_canonical_place()
    test_parse_of_render_is_the_same_record()
    test_team_owner_renders_as_a_team_member()
    test_description_with_a_line_feed_renders_as_backslash_n_and_round_trips()
    test_non_ascii_nfc_text_round_trips_unescaped()
    test_unicode_escape_in_input_renders_as_the_utf8_character()
    test_quote_and_backslash_in_a_description_are_escaped_and_round_trip()
    test_description_and_display_name_at_their_limits_round_trip()
    test_empty_description_round_trips()
    test_check_record_accepts_a_record_built_in_code_and_renders_it()
    test_check_record_accepts_a_built_record_with_no_credential_keys()
    test_check_record_refuses_a_display_name_of_65_characters_like_parse_record()
    test_check_record_refuses_kinds_on_a_record_without_auth_like_parse_record()
    test_check_record_refuses_a_setting_name_outside_the_name_grammar()
    test_is_pointer_only_is_true_without_auth_and_false_with_it()
    test_records_that_differ_in_status_url_or_auth_are_not_equal()
    test_two_credential_keys_render_in_order_and_round_trip()
    test_records_that_differ_only_in_a_credential_key_are_not_equal()
    print("PASS app_record test_round_trip")
