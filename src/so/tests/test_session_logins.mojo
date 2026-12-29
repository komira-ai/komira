# The Postgres login source of a session (`session_logins.mojo`).
#
# The session registers its Postgres scan kinds before any credential exists,
# so the handle they hold must read the credentials as they are when a scan
# connects. Rows:
#   * test_a_password_sealed_after_the_handle_is_its_login: a handle made
#     before the seal returns the sealed user and password, byte for byte.
#   * test_a_reseal_is_the_next_login: sealing a new password under the same
#     name is what the handle (and a copy of it) returns next.
#   * test_a_name_with_no_value_is_unbound: an unsealed name and the empty name
#     are refused as CREDENTIAL_UNBOUND, word for word.
#   * test_another_kind_is_a_kind_mismatch: a Bearer sealed under the name is
#     refused as CREDENTIAL_KIND_MISMATCH naming the location and the kind,
#     and the message holds no value.
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from db_source_postgres import PgLoginSource
from so import (
    KOMIRA_BIND_SESSION,
    KOMIRA_CRED_BEARER,
    KOMIRA_CRED_PASSWORD,
    KOMIRA_FIELD_PASSWORD,
    KOMIRA_FIELD_TOKEN,
    KOMIRA_FIELD_USER,
    SessionCredentials,
)
from so.session_logins import SessionLogins

comptime _LOC = "postgres://db.example.com:5432/crm table=public.orders"


def _seal_password(
    mut c: SessionCredentials, name: String, user: String, password: String
) raises:
    var id = c.add(KOMIRA_CRED_PASSWORD, name)
    c.set(id, KOMIRA_FIELD_USER, user.as_bytes())
    c.set(id, KOMIRA_FIELD_PASSWORD, password.as_bytes())
    c.seal(id, KOMIRA_BIND_SESSION)


def _password_text[L: PgLoginSource](logins: L, name: String) raises -> String:
    var login = logins.login(name, String(_LOC))
    return String(StringSlice(from_utf8=login.password.revealed_bytes()))


def test_a_password_sealed_after_the_handle_is_its_login() raises:
    var c = SessionCredentials()
    var logins = SessionLogins(c)
    _seal_password(c, "uri.3f9a0c1d2b7e4a51", "app", "s3crét-zq9")
    var login = logins.login(String("uri.3f9a0c1d2b7e4a51"), String(_LOC))
    assert_equal(login.user, String("app"))
    assert_equal(
        String(StringSlice(from_utf8=login.password.revealed_bytes())),
        String("s3crét-zq9"),
    )


def test_a_reseal_is_the_next_login() raises:
    var c = SessionCredentials()
    var logins = SessionLogins(c)
    var copy = logins.copy()
    _seal_password(c, "pg", "app", "first-zq9")
    assert_equal(_password_text(logins, "pg"), String("first-zq9"))
    _seal_password(c, "pg", "app", "second-zq9")
    assert_equal(_password_text(logins, "pg"), String("second-zq9"))
    assert_equal(_password_text(copy, "pg"), String("second-zq9"))


def test_a_name_with_no_value_is_unbound() raises:
    var c = SessionCredentials()
    var logins = SessionLogins(c)
    _seal_password(c, "pg", "app", "pw-zq9")
    var names = List[String]()
    names.append(String("other"))
    names.append(String(""))
    for i in range(len(names)):
        var refused = False
        try:
            _ = logins.login(names[i], String(_LOC))
        except e:
            refused = True
            assert_equal(
                String(e),
                String("CREDENTIAL_UNBOUND: credential=")
                + names[i]
                + " has no sealed value on this session",
            )
        assert_true(refused)


def test_another_kind_is_a_kind_mismatch() raises:
    var c = SessionCredentials()
    var logins = SessionLogins(c)
    var id = c.add(KOMIRA_CRED_BEARER, "pg")
    c.set(id, KOMIRA_FIELD_TOKEN, String("tok-zq9").as_bytes())
    c.seal(id, KOMIRA_BIND_SESSION)
    var refused = False
    try:
        _ = logins.login(String("pg"), String(_LOC))
    except e:
        refused = True
        var text = String(e)
        assert_equal(
            text,
            String(
                "CREDENTIAL_KIND_MISMATCH: credential=pg:"
                " postgres://db.example.com:5432/crm table=public.orders logs"
                " in with a Password, and the value sealed under the name is"
                " of kind BearerToken"
            ),
        )
        assert_false("zq9" in text)
    assert_true(refused)


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_password_sealed_after_the_handle_is_its_login]()
    suite.test[test_a_reseal_is_the_next_login]()
    suite.test[test_a_name_with_no_value_is_unbound]()
    suite.test[test_another_kind_is_a_kind_mismatch]()
    suite^.run()
