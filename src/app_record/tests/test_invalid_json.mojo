# =============================================================================
# test_invalid_json.mojo -- the body of a record is one UTF-8 JSON object with
#   no duplicate keys, and is at most RECORD_MAX_DOCUMENT_BYTES long.
# =============================================================================
#
# What it holds:
#   - text that is not one JSON object (empty, not JSON, trailing garbage, a
#     trailing comma, a root that is an array, string, number or null) is
#     refused as `invalid_json` with the empty field;
#   - nesting of 128 containers is parsed and 129 is `invalid_json`; a body
#     that parses is then read by the schema (`unknown_field`);
#   - a member named twice is `duplicate_key` at the second one, in document
#     order, at the root and inside a kind, and before the secret checks;
#   - a body of exactly RECORD_MAX_DOCUMENT_BYTES parses, and one byte more is
#     `body_too_large`, whether or not it is JSON;
#   - a refusal writes `<code> at <field>: <message>`, or `<code>: <message>`
#     with no field.
# =============================================================================

from std.testing import assert_equal, assert_true

from app_record import RECORD_MAX_DOCUMENT_BYTES, RecordError, parse_record


comptime _LEDGER = (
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

comptime _INVALID_JSON_MESSAGE = "the body is not one JSON object"
comptime _DUPLICATE_MESSAGE = "the object names this member twice"


def _ledger() -> String:
    return String(_LEDGER)


# The error `text` is refused with; a code of "accepted" when it is not.
def _refusal(text: String) -> RecordError:
    try:
        _ = parse_record(text)
    except e:
        return e.copy()
    return RecordError("accepted", String(""), String(""))


def _repeat(piece: String, n: Int) -> String:
    var s = String("")
    for _ in range(n):
        s += piece
    return s^


# The ledger with an unknown member `zz` holding `depth - 1` nested arrays, so
# the document is `depth` containers deep (the root object is the first).
def _nested(depth: Int) -> String:
    var inner = _repeat("[", depth - 1) + _repeat("]", depth - 1)
    return _ledger().replace('{"name":"ledger",', '{"zz":' + inner + ',"name":"ledger",')


def _assert_invalid_json(text: String) raises:
    var e = _refusal(text)
    assert_equal(e.code, "invalid_json")
    assert_equal(e.field, "")
    assert_equal(e.message, _INVALID_JSON_MESSAGE)


def _assert_refusal(text: String, code: String, field: String) raises:
    var e = _refusal(text)
    assert_equal(e.code, code)
    assert_equal(e.field, field)


def test_a_valid_record_is_the_baseline_for_every_case() raises:
    assert_equal(_refusal(_ledger()).code, "accepted")


def test_empty_text_is_invalid_json() raises:
    _assert_invalid_json("")


def test_white_space_only_is_invalid_json() raises:
    _assert_invalid_json(" \n\t ")


def test_text_that_is_not_json_is_invalid_json() raises:
    _assert_invalid_json("not json")


def test_garbage_after_an_object_is_invalid_json() raises:
    _assert_invalid_json(_ledger() + " x")
    _assert_invalid_json(_ledger() + "{}")


def test_an_unterminated_object_is_invalid_json() raises:
    _assert_invalid_json('{"name":"ledger"')


def test_a_trailing_comma_is_invalid_json() raises:
    _assert_invalid_json('{"name":"ledger",}')
    _assert_invalid_json(_ledger().replace('"required":true', '"required":true,'))


def test_a_root_array_is_invalid_json() raises:
    _assert_invalid_json("[" + _ledger() + "]")
    _assert_invalid_json("[]")


def test_a_root_string_is_invalid_json() raises:
    _assert_invalid_json('"ledger"')


def test_a_root_number_is_invalid_json() raises:
    _assert_invalid_json("42")


def test_a_root_null_is_invalid_json() raises:
    _assert_invalid_json("null")


def test_a_root_boolean_is_invalid_json() raises:
    _assert_invalid_json("true")


def test_nesting_of_129_containers_is_invalid_json() raises:
    _assert_invalid_json(_nested(129))


def test_nesting_of_128_containers_is_parsed_and_the_member_is_unknown() raises:
    _assert_refusal(_nested(128), "unknown_field", "/zz")


def test_nesting_of_100_inside_an_unknown_member_is_unknown_field() raises:
    _assert_refusal(_nested(101), "unknown_field", "/zz")


def test_nesting_of_a_million_arrays_is_invalid_json() raises:
    _assert_invalid_json(_repeat("[", 100000))


def test_a_second_name_at_the_root_is_duplicate_key() raises:
    var text = _ledger().replace('"settings":', '"name":"other","settings":')
    var e = _refusal(text)
    assert_equal(e.code, "duplicate_key")
    assert_equal(e.field, "/name")
    assert_equal(e.message, _DUPLICATE_MESSAGE)


def test_a_duplicate_with_an_equal_value_is_still_duplicate_key() raises:
    var text = _ledger().replace('"settings":', '"name":"ledger","settings":')
    _assert_refusal(text, "duplicate_key", "/name")


def test_a_second_name_in_a_kind_is_duplicate_key() raises:
    var text = _ledger().replace(
        '"name":"export_failed",', '"name":"export_failed","name":"other",'
    )
    var e = _refusal(text)
    assert_equal(e.code, "duplicate_key")
    assert_equal(e.field, "/notification_kinds/0/name")
    assert_equal(e.message, _DUPLICATE_MESSAGE)


def test_a_duplicate_key_inside_an_unknown_member_is_duplicate_key() raises:
    var text = _ledger().replace('{"name":"ledger",', '{"zz":{"a":1,"a":2},"name":"ledger",')
    _assert_refusal(text, "duplicate_key", "/zz/a")


def test_a_duplicate_key_is_reported_before_an_unknown_member() raises:
    var text = _ledger().replace('{"name":"ledger",', '{"zz":1,"name":"ledger",')
    text = text.replace('"settings":', '"name":"other","settings":')
    _assert_refusal(text, "duplicate_key", "/name")


def test_duplicates_are_reported_in_document_order_nested_first() raises:
    var text = _ledger().replace(
        '"person":"0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"',
        '"person":"0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68","person":"other"',
    )
    text = text.replace('"settings":', '"name":"other","settings":')
    _assert_refusal(text, "duplicate_key", "/owner/person")


def test_duplicates_are_reported_in_document_order_root_first() raises:
    var text = _ledger().replace(
        '"person":"0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"',
        '"person":"0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68","person":"other"',
    )
    text = text.replace('"environment_id":"demo",', '"environment_id":"demo","name":"other",')
    _assert_refusal(text, "duplicate_key", "/name")


def test_a_duplicated_secret_member_is_duplicate_key_not_a_secret_refusal() raises:
    var text = _ledger().replace(
        '{"name":"ledger",', '{"client_secret":"a","client_secret":"b","name":"ledger",'
    )
    _assert_refusal(text, "duplicate_key", "/client_secret")


def test_a_single_secret_member_is_a_secret_refusal() raises:
    var text = _ledger().replace('{"name":"ledger",', '{"client_secret":"a","name":"ledger",')
    _assert_refusal(text, "secret_field_refused", "/client_secret")


def test_a_body_of_exactly_the_limit_is_not_too_large() raises:
    var pad = RECORD_MAX_DOCUMENT_BYTES - _ledger().byte_length()
    assert_true(pad > 0)
    var text = _ledger().replace('{"name":"ledger"', "{" + _repeat(" ", pad) + '"name":"ledger"')
    assert_equal(text.byte_length(), RECORD_MAX_DOCUMENT_BYTES)
    assert_equal(_refusal(text).code, "accepted")


def test_a_body_one_byte_over_the_limit_is_body_too_large() raises:
    var pad = RECORD_MAX_DOCUMENT_BYTES + 1 - _ledger().byte_length()
    var text = _ledger().replace('{"name":"ledger"', "{" + _repeat(" ", pad) + '"name":"ledger"')
    assert_equal(text.byte_length(), RECORD_MAX_DOCUMENT_BYTES + 1)
    var e = _refusal(text)
    assert_equal(e.code, "body_too_large")
    assert_equal(e.field, "")
    assert_equal(e.message, "the body is over 262144 bytes")


def test_a_body_over_the_limit_is_too_large_before_it_is_read_as_json() raises:
    var e = _refusal(_repeat("x", RECORD_MAX_DOCUMENT_BYTES + 1))
    assert_equal(e.code, "body_too_large")
    assert_equal(e.field, "")


def test_a_refusal_with_a_field_writes_code_at_field_and_message() raises:
    var text = _ledger().replace('"settings":', '"name":"other","settings":')
    var msg = String("")
    try:
        _ = parse_record(text)
    except e:
        msg = String(e)
    assert_equal(msg, "duplicate_key at /name: the object names this member twice")


def test_a_refusal_with_no_field_writes_code_and_message() raises:
    var msg = String("")
    try:
        _ = parse_record("not json")
    except e:
        msg = String(e)
    assert_equal(msg, "invalid_json: the body is not one JSON object")


def main() raises:
    test_a_valid_record_is_the_baseline_for_every_case()
    test_empty_text_is_invalid_json()
    test_white_space_only_is_invalid_json()
    test_text_that_is_not_json_is_invalid_json()
    test_garbage_after_an_object_is_invalid_json()
    test_an_unterminated_object_is_invalid_json()
    test_a_trailing_comma_is_invalid_json()
    test_a_root_array_is_invalid_json()
    test_a_root_string_is_invalid_json()
    test_a_root_number_is_invalid_json()
    test_a_root_null_is_invalid_json()
    test_a_root_boolean_is_invalid_json()
    test_nesting_of_129_containers_is_invalid_json()
    test_nesting_of_128_containers_is_parsed_and_the_member_is_unknown()
    test_nesting_of_100_inside_an_unknown_member_is_unknown_field()
    test_nesting_of_a_million_arrays_is_invalid_json()
    test_a_second_name_at_the_root_is_duplicate_key()
    test_a_duplicate_with_an_equal_value_is_still_duplicate_key()
    test_a_second_name_in_a_kind_is_duplicate_key()
    test_a_duplicate_key_inside_an_unknown_member_is_duplicate_key()
    test_a_duplicate_key_is_reported_before_an_unknown_member()
    test_duplicates_are_reported_in_document_order_nested_first()
    test_duplicates_are_reported_in_document_order_root_first()
    test_a_duplicated_secret_member_is_duplicate_key_not_a_secret_refusal()
    test_a_single_secret_member_is_a_secret_refusal()
    test_a_body_of_exactly_the_limit_is_not_too_large()
    test_a_body_one_byte_over_the_limit_is_body_too_large()
    test_a_body_over_the_limit_is_too_large_before_it_is_read_as_json()
    test_a_refusal_with_a_field_writes_code_at_field_and_message()
    test_a_refusal_with_no_field_writes_code_and_message()
    print("PASS app_record test_invalid_json")
