# =============================================================================
# Text rules of the registration record: display_name, the top-level
# description, and the nested descriptions of kinds and settings.
#
# Each text is refused with `invalid_value` at its own JSON Pointer when it
#   * is not in Unicode Normalization Form C (a decomposed sequence, a
#     singleton such as U+212B, conjoining jamo, a mis-ordered or composable
#     run of combining marks);
#   * holds a `Cc` code point (tab, U+007F, U+0085), except a line feed in the
#     top-level description alone;
#   * holds U+2028 or U+2029 in display_name (the one-line member);
#   * starts or ends with a `White_Space` code point.
# White space inside a text, an empty top-level description, text wholly below
# U+0300 and composed forms are accepted. Within the rules pass the texts are
# checked in order display_name, description, kinds, settings, and before the
# name rules (duplicate_entry, reserved_kind).
# =============================================================================

from std.testing import assert_equal

from app_record import (
    INVALID_VALUE,
    RecordError,
    parse_record,
    render_record,
)

comptime _D = "/display_name"
comptime _T = "/description"
comptime _K = "/notification_kinds/1/description"
comptime _S = "/settings/1/description"


def _record(
    display: String,
    top: String,
    kind0: String,
    kind1: String,
    set0: String,
    set1: String,
) -> String:
    # The canonical record with two kinds and two settings; each argument is
    # the inside of one JSON string.
    return (
        String('{"name":"ledger","environment_id":"demo",')
        + '"organization_id":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90",'
        + '"display_name":"' + display + '","description":"' + top + '",'
        + '"url":"https://ledger.demo.example/",'
        + '"owner":{"person":"0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"},'
        + '"auth":{"credential_keys":[{"kty":"EC","crv":"P-256",'
        + '"x":"f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU",'
        + '"y":"x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0"}]},'
        + '"notification_kinds":['
        + '{"name":"export_failed","default_severity":"error","description":"'
        + kind0 + '"},'
        + '{"name":"export_done","default_severity":"info","description":"'
        + kind1 + '"}],'
        + '"health_url":"https://ledger.demo.example/healthz",'
        + '"settings":['
        + '{"name":"database_password_ref","type":"secret_ref","required":true,"description":"'
        + set0 + '"},'
        + '{"name":"retry_limit","type":"integer","required":false,"description":"'
        + set1 + '"}]}'
    )


def _with_display(v: String) -> String:
    return _record(v, "Expense reports.", "Export failed.", "Export done.", "Password.", "Retries.")


def _with_top(v: String) -> String:
    return _record("Ledger", v, "Export failed.", "Export done.", "Password.", "Retries.")


def _with_kind(v: String) -> String:
    return _record("Ledger", "Expense reports.", "Export failed.", v, "Password.", "Retries.")


def _with_setting(v: String) -> String:
    return _record("Ledger", "Expense reports.", "Export failed.", "Export done.", "Password.", v)


def _refusal(text: String) raises -> RecordError:
    var caught = Optional[RecordError]()
    try:
        _ = parse_record(text)
    except e:
        caught = Optional[RecordError](e.copy())
    if not caught:
        raise Error("the record was accepted")
    return caught.value().copy()


def _assert_invalid_at(text: String, field: String) raises:
    var e = _refusal(text)
    assert_equal(e.code, String(INVALID_VALUE))
    assert_equal(e.field, field)


def _assert_accepted(text: String) raises:
    _ = parse_record(text)


def _assert_refused_in_all(v: String) raises:
    _assert_invalid_at(_with_display(v), _D)
    _assert_invalid_at(_with_top(v), _T)
    _assert_invalid_at(_with_kind(v), _K)
    _assert_invalid_at(_with_setting(v), _S)


def _assert_refused_outside_top(v: String) raises:
    _assert_invalid_at(_with_display(v), _D)
    _assert_invalid_at(_with_kind(v), _K)
    _assert_invalid_at(_with_setting(v), _S)


def _assert_accepted_in_all(v: String) raises:
    _assert_accepted(_with_display(v))
    _assert_accepted(_with_top(v))
    _assert_accepted(_with_kind(v))
    _assert_accepted(_with_setting(v))


def test_base_record_with_plain_texts_is_accepted() raises:
    var text = _with_display("Ledger")
    assert_equal(render_record(parse_record(text)), text)


def test_precomposed_e_acute_is_accepted_in_every_text() raises:
    _assert_accepted_in_all("caf\\u00e9")


def test_e_with_combining_acute_is_refused_in_every_text() raises:
    _assert_refused_in_all("cafe\\u0301")


def test_hangul_syllable_is_accepted_and_its_jamo_are_refused() raises:
    _assert_accepted_in_all("\\uac00")
    _assert_refused_in_all("\\u1100\\u1161")


def test_angstrom_sign_is_refused_and_a_ring_above_is_accepted() raises:
    _assert_refused_in_all("\\u212b")
    _assert_accepted_in_all("\\u00c5")


def test_dot_below_then_acute_on_e_is_refused_but_its_composed_forms_pass() raises:
    # e U+0323 U+0301 composes to U+1EB9 U+0301, so it is not NFC.
    _assert_refused_in_all("e\\u0323\\u0301")
    _assert_accepted_in_all("\\u1ec7")
    _assert_accepted_in_all("\\u1eb9\\u0301")


def test_marks_in_the_wrong_canonical_order_are_refused() raises:
    _assert_refused_in_all("a\\u0301\\u0323")
    _assert_refused_in_all("e\\u0301\\u0323")


def test_a_mark_that_composes_with_nothing_stays_after_its_letter() raises:
    _assert_accepted_in_all("x\\u0301")


def test_text_wholly_below_u0300_is_accepted() raises:
    _assert_accepted_in_all("Plain ASCII ~ \\u00ff \\u02ff")


def test_tab_del_and_next_line_are_refused_in_every_text() raises:
    _assert_refused_in_all("a\\tb")
    _assert_refused_in_all("a\\u007fb")
    _assert_refused_in_all("a\\u0085b")


def test_other_control_characters_are_refused_in_every_text() raises:
    _assert_refused_in_all("a\\u0001b")
    _assert_refused_in_all("a\\u001fb")
    _assert_refused_in_all("a\\u0080b")
    _assert_refused_in_all("a\\u009fb")
    _assert_refused_in_all("a\\rb")


def test_line_feed_is_accepted_in_the_top_level_description_only() raises:
    var record = parse_record(_with_top("line one\\nline two"))
    assert_equal(record.description, String("line one\nline two"))
    _assert_refused_outside_top("line one\\nline two")


def test_line_and_paragraph_separators_are_refused_in_display_name() raises:
    _assert_invalid_at(_with_display("a\\u2028b"), _D)
    _assert_invalid_at(_with_display("a\\u2029b"), _D)


def test_line_and_paragraph_separators_are_accepted_inside_other_texts() raises:
    _assert_accepted(_with_top("a\\u2028b\\u2029c"))
    _assert_accepted(_with_kind("a\\u2028b\\u2029c"))
    _assert_accepted(_with_setting("a\\u2028b\\u2029c"))


def test_leading_white_space_is_refused_in_every_text() raises:
    _assert_refused_in_all(" a")
    _assert_refused_in_all("\\u00a0a")
    _assert_refused_in_all("\\u3000a")
    _assert_refused_in_all("\\u2003a")


def test_trailing_white_space_is_refused_in_every_text() raises:
    _assert_refused_in_all("a ")
    _assert_refused_in_all("a\\u00a0")
    _assert_refused_in_all("a\\u3000")
    _assert_refused_in_all("a\\u2003")


def test_trailing_line_separator_is_refused_in_a_description() raises:
    _assert_invalid_at(_with_top("a\\u2028"), _T)
    _assert_invalid_at(_with_kind("a\\u2028"), _K)
    _assert_invalid_at(_with_setting("a\\u2028"), _S)


def test_trailing_line_feed_is_refused_in_the_top_level_description() raises:
    _assert_invalid_at(_with_top("a\\n"), _T)
    _assert_invalid_at(_with_top("\\na"), _T)


def test_white_space_only_text_is_refused() raises:
    _assert_refused_in_all(" ")
    _assert_refused_in_all("\\u3000")


def test_white_space_inside_a_text_is_accepted() raises:
    _assert_accepted_in_all("a b")
    _assert_accepted_in_all("a\\u00a0b")
    _assert_accepted_in_all("a\\u3000b")
    _assert_accepted_in_all("a  b")


def test_empty_top_level_description_is_accepted() raises:
    var record = parse_record(_with_top(""))
    assert_equal(record.description, String(""))


def test_refusal_messages_are_exact() raises:
    var control = _refusal(_with_display("a\\tb"))
    assert_equal(control.message, String("the text holds a control character"))
    var one_line = _refusal(_with_display("a\\u2028b"))
    assert_equal(one_line.message, String("the text must be one line"))
    var space = _refusal(_with_top(" a"))
    assert_equal(space.message, String("the text starts or ends with white space"))
    var nfc = _refusal(_with_kind("e\\u0301"))
    assert_equal(
        nfc.message, String("the text is not in Unicode Normalization Form C")
    )
    assert_equal(
        String(nfc),
        String(
            "invalid_value at /notification_kinds/1/description: the text is"
            " not in Unicode Normalization Form C"
        ),
    )


def test_display_name_is_checked_before_description() raises:
    _assert_invalid_at(
        _record("e\\u0301", "e\\u0301", "e\\u0301", "e\\u0301", "e\\u0301", "e\\u0301"), _D
    )


def test_description_is_checked_before_kinds_and_settings() raises:
    _assert_invalid_at(
        _record("Ledger", "e\\u0301", "e\\u0301", "e\\u0301", "e\\u0301", "e\\u0301"), _T
    )


def test_kinds_are_checked_in_order_and_before_settings() raises:
    _assert_invalid_at(
        _record("Ledger", "Top.", "Ok.", "e\\u0301", "e\\u0301", "e\\u0301"), _K
    )
    _assert_invalid_at(
        _record("Ledger", "Top.", "e\\u0301", "e\\u0301", "e\\u0301", "e\\u0301"),
        "/notification_kinds/0/description",
    )


def test_settings_are_checked_in_order() raises:
    _assert_invalid_at(
        _record("Ledger", "Top.", "Ok.", "Ok.", "e\\u0301", "e\\u0301"),
        "/settings/0/description",
    )
    _assert_invalid_at(
        _record("Ledger", "Top.", "Ok.", "Ok.", "Ok.", "e\\u0301"), _S
    )


def test_texts_are_checked_before_the_name_rules() raises:
    var health = _with_kind("e\\u0301").replace("export_done", "health")
    _assert_invalid_at(health, _K)
    var duplicate = _with_setting("e\\u0301").replace("retry_limit", "database_password_ref")
    _assert_invalid_at(duplicate, _S)


def test_every_white_space_code_point_is_refused_at_the_edges() raises:
    var spaces = List[Int]()
    spaces.append(0x1680)
    spaces.append(0x2000)
    spaces.append(0x2005)
    spaces.append(0x200A)
    spaces.append(0x202F)
    spaces.append(0x205F)
    for i in range(len(spaces)):
        _assert_invalid_at(_with_display(chr(spaces[i]) + "Ledger"), _D)
        _assert_invalid_at(_with_top(String("Expense reports.") + chr(spaces[i])), _T)


def test_format_characters_that_are_not_white_space_are_accepted_at_the_edges() raises:
    # U+200B and U+FEFF are format characters (Cf), U+1FFF and U+200B sit just
    # outside the U+2000..U+200A run: none has the White_Space property.
    _assert_accepted(_with_display(chr(0x200B) + "Ledger"))
    _assert_accepted(_with_display(String("Ledger") + chr(0xFEFF)))
    _assert_accepted(_with_display(chr(0x1FFF) + "Ledger"))


def test_a_leading_jamo_before_a_combining_mark_is_nfc() raises:
    # U+1100 composes only with a vowel jamo; before U+0301 it stays apart.
    _assert_accepted(_with_top(chr(0x1100) + chr(0x0301) + "x"))


def main() raises:
    test_base_record_with_plain_texts_is_accepted()
    test_precomposed_e_acute_is_accepted_in_every_text()
    test_e_with_combining_acute_is_refused_in_every_text()
    test_hangul_syllable_is_accepted_and_its_jamo_are_refused()
    test_angstrom_sign_is_refused_and_a_ring_above_is_accepted()
    test_dot_below_then_acute_on_e_is_refused_but_its_composed_forms_pass()
    test_marks_in_the_wrong_canonical_order_are_refused()
    test_a_mark_that_composes_with_nothing_stays_after_its_letter()
    test_text_wholly_below_u0300_is_accepted()
    test_tab_del_and_next_line_are_refused_in_every_text()
    test_other_control_characters_are_refused_in_every_text()
    test_line_feed_is_accepted_in_the_top_level_description_only()
    test_line_and_paragraph_separators_are_refused_in_display_name()
    test_line_and_paragraph_separators_are_accepted_inside_other_texts()
    test_leading_white_space_is_refused_in_every_text()
    test_trailing_white_space_is_refused_in_every_text()
    test_trailing_line_separator_is_refused_in_a_description()
    test_trailing_line_feed_is_refused_in_the_top_level_description()
    test_white_space_only_text_is_refused()
    test_white_space_inside_a_text_is_accepted()
    test_empty_top_level_description_is_accepted()
    test_refusal_messages_are_exact()
    test_display_name_is_checked_before_description()
    test_description_is_checked_before_kinds_and_settings()
    test_kinds_are_checked_in_order_and_before_settings()
    test_settings_are_checked_in_order()
    test_texts_are_checked_before_the_name_rules()
    test_every_white_space_code_point_is_refused_at_the_edges()
    test_format_characters_that_are_not_white_space_are_accepted_at_the_edges()
    test_a_leading_jamo_before_a_combining_mark_is_nfc()
    print("PASS app_record test_text_rules")
