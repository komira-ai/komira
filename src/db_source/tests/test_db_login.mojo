# `DbLogin` and `DbLoginSource`: a login holds the user it was given and a
# password that reveals only through `revealed_bytes`; a source implementing
# the trait hands back the login sealed under a credential name, sees the
# location of the connection (a Postgres or a MySQL one), and refuses a name
# it does not hold.

from std.testing import TestSuite, assert_equal

from db_source import DbLogin, DbLoginSource
from secret_store import SecretValue


struct FixedLogin(DbLoginSource):
    var credential: String
    var user: String
    var password: String
    var last_location: String

    def __init__(
        out self, var credential: String, var user: String, var password: String
    ):
        self.credential = credential^
        self.user = user^
        self.password = password^
        self.last_location = String()

    def __init__(out self, *, copy: Self):
        self.credential = copy.credential.copy()
        self.user = copy.user.copy()
        self.password = copy.password.copy()
        self.last_location = copy.last_location.copy()

    def login(self, credential: String, location: String) raises -> DbLogin:
        if credential != self.credential:
            raise Error("CREDENTIAL_UNBOUND: " + credential + " at " + location)
        return DbLogin(self.user.copy(), SecretValue.from_string(self.password))


def _password_text[L: DbLoginSource](
    source: L, credential: String, location: String
) raises -> String:
    var login = source.login(credential, location)
    return String(StringSlice(from_utf8=login.password.revealed_bytes()))


def test_a_login_holds_its_user_and_password() raises:
    var login = DbLogin("shop_reader", SecretValue.from_string("hunter2"))
    assert_equal(login.user, "shop_reader")
    assert_equal(
        String(StringSlice(from_utf8=login.password.revealed_bytes())),
        "hunter2",
    )


def test_a_source_hands_back_the_login_of_a_postgres_location() raises:
    var source = FixedLogin("uri.0123456789abcdef", "pg_user", "pg_pass")
    assert_equal(
        _password_text(
            source,
            "uri.0123456789abcdef",
            "postgres://127.0.0.1:5432/shop table=public.orders",
        ),
        "pg_pass",
    )


def test_a_source_hands_back_the_login_of_a_mysql_location() raises:
    var source = FixedLogin("uri.0123456789abcdef", "my_user", "my_pass")
    var login = source.login(
        "uri.0123456789abcdef", "mysql://127.0.0.1:3306/shop table=orders"
    )
    assert_equal(login.user, "my_user")


def test_a_source_refuses_a_credential_it_does_not_hold() raises:
    var source = FixedLogin("uri.0123456789abcdef", "u", "p")
    var message = String()
    try:
        _ = source.login("uri.ffffffffffffffff", "mysql://127.0.0.1:3306/shop")
    except e:
        message = String(e)
    assert_equal(
        message,
        "CREDENTIAL_UNBOUND: uri.ffffffffffffffff at mysql://127.0.0.1:3306/shop",
    )


def test_a_copy_of_a_source_hands_back_the_same_login() raises:
    var source = FixedLogin("c", "u", "pw")
    var copied = source.copy()
    assert_equal(_password_text(copied, "c", "mysql://127.0.0.1:3306/d"), "pw")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
