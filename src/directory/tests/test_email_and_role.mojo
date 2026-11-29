# =============================================================================
# test_email_and_role.mojo -- normalize_email and Role, with no database.
# =============================================================================
#
#   test_normalize_email_trims_and_folds_ascii
#       leading and trailing space, tab, line feed and carriage return are cut,
#       `A`-`Z` become `a`-`z`; inner spaces stay
#   test_normalize_email_keeps_other_bytes
#       non-ASCII letters (a two-byte and a four-byte character) are kept byte
#       for byte and not case-folded; a vertical tab and a form feed are not
#       trimmed; an all-whitespace and an empty email give ""
#   test_role_ordinals_and_order
#       the stored ordinals 0, 1, 2, their names, at_least in privilege order
#   test_role_refuses_unknown_values
#       an unknown ordinal (3, -1) or name (`Admin`, ``, `owner`) raises with
#       the value in the text, never a role
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from directory import (
    ERR_UNKNOWN_ROLE,
    ERR_UNKNOWN_ROLE_NAME,
    ROLE_ADMIN,
    ROLE_DEVELOPER,
    ROLE_VIEWER,
    Role,
    normalize_email,
)


def test_normalize_email_trims_and_folds_ascii() raises:
    assert_equal(normalize_email(" \t\r\nBob.Smith@Example.COM\n\r\t "), "bob.smith@example.com")
    assert_equal(normalize_email("ABCDEFGHIJKLMNOPQRSTUVWXYZ@Z"), "abcdefghijklmnopqrstuvwxyz@z")
    assert_equal(normalize_email("a b@x"), "a b@x", "an inner space is kept")
    assert_equal(normalize_email("already@lower.example"), "already@lower.example")
    assert_equal(normalize_email("@[]^_`{"), "@[]^_`{", "the bytes beside A-Z are not folded")


def test_normalize_email_keeps_other_bytes() raises:
    assert_equal(normalize_email("  Ünïcode@Ex.test "), "Ünïcode@ex.test")
    assert_equal(normalize_email("𝔘ser@X"), "𝔘ser@x")
    assert_equal(normalize_email("\x0bA@b\x0c"), "\x0ba@b\x0c", "vertical tab and form feed are not trimmed")
    assert_equal(normalize_email(" \t\n\r "), "")
    assert_equal(normalize_email(""), "")


def test_role_ordinals_and_order() raises:
    assert_equal(Role.viewer().to_int(), ROLE_VIEWER)
    assert_equal(Role.developer().to_int(), ROLE_DEVELOPER)
    assert_equal(Role.admin().to_int(), ROLE_ADMIN)
    assert_equal(ROLE_VIEWER, 0)
    assert_equal(ROLE_DEVELOPER, 1)
    assert_equal(ROLE_ADMIN, 2)
    assert_true(Role.from_int(0) == Role.viewer())
    assert_true(Role.from_int(1) == Role.developer())
    assert_true(Role.from_int(2) == Role.admin())
    assert_true(Role.from_str("viewer") == Role.viewer())
    assert_true(Role.from_str("developer") == Role.developer())
    assert_true(Role.from_str("admin") == Role.admin())
    assert_equal(String(Role.viewer()), "viewer")
    assert_equal(Role.developer().name(), "developer")
    assert_equal(Role.admin().name(), "admin")
    assert_true(Role.admin().is_admin())
    assert_false(Role.developer().is_admin())
    assert_true(Role.admin() != Role.viewer())
    assert_false(Role.admin() != Role.admin())
    assert_true(Role.admin().at_least(Role.developer()))
    assert_true(Role.developer().at_least(Role.developer()))
    assert_false(Role.viewer().at_least(Role.developer()))
    assert_false(Role.developer().at_least(Role.admin()))


def _ordinal_refusal(ordinal: Int) -> String:
    try:
        return String("decoded ") + Role.from_int(ordinal).name()
    except e:
        return String(e)


def _name_refusal(name: String) -> String:
    try:
        return String("decoded ") + Role.from_str(name).name()
    except e:
        return String(e)


def test_role_refuses_unknown_values() raises:
    assert_equal(_ordinal_refusal(3), String(ERR_UNKNOWN_ROLE) + "3")
    assert_equal(_ordinal_refusal(-1), String(ERR_UNKNOWN_ROLE) + "-1")
    assert_equal(_name_refusal("Admin"), String(ERR_UNKNOWN_ROLE_NAME) + "Admin")
    assert_equal(_name_refusal(""), String(ERR_UNKNOWN_ROLE_NAME))
    assert_equal(_name_refusal("owner"), String(ERR_UNKNOWN_ROLE_NAME) + "owner")


def main() raises:
    test_normalize_email_trims_and_folds_ascii()
    test_normalize_email_keeps_other_bytes()
    test_role_ordinals_and_order()
    test_role_refuses_unknown_values()
    print("PASS directory test_email_and_role")
