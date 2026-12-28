# `check_server_location`: each rule of a Postgres server location, each
# refused character of the host and of the database, the port boundaries and
# the tls values, every message by full equality, and that no message holds
# the value that was refused.

from std.testing import TestSuite, assert_equal, assert_false

from db_source import check_server_location


def _error(
    host: String, port: Int64, database: String, tls: String
) -> String:
    try:
        check_server_location("postgres.table", host, port, database, tls)
    except e:
        return String(e)
    return String("<no error>")


def _host(host: String) -> String:
    return _error(host, 5432, "shop", "verify-full")


def _database(database: String) -> String:
    return _error("db.internal", 5432, database, "verify-full")


def _refused(reason: String) -> String:
    return String("DATABASE_LOCATION_REFUSED: decode postgres.table: ") + reason


def test_a_plain_name_and_an_ipv4_literal_are_accepted() raises:
    assert_equal(_error("db.internal", 5432, "shop", "verify-full"), "<no error>")
    assert_equal(_error("192.0.2.7", 5432, "shop", "require"), "<no error>")
    assert_equal(_error("::1", 5432, "my-shop_2", "require"), "<no error>")


def test_an_empty_host_is_refused() raises:
    assert_equal(_host(""), _refused("the param 'host' is empty"))


def test_an_empty_database_is_refused() raises:
    assert_equal(_database(""), _refused("the param 'database' is empty"))


def test_the_host_names_each_refused_character() raises:
    var chars = String("@/?#=")
    for c in chars.codepoint_slices():
        assert_equal(
            _host(String("a") + String(c) + String("b")),
            _refused(
                "the param 'host' holds '"
                + String(c)
                + "', which komira refuses in a host"
            ),
        )


def test_the_database_names_each_refused_character() raises:
    var chars = String("@/?#=")
    for c in chars.codepoint_slices():
        assert_equal(
            _database(String("a") + String(c) + String("b")),
            _refused(
                "the param 'database' holds '"
                + String(c)
                + "', which komira refuses in a database name"
            ),
        )


def test_a_space_is_named_not_quoted() raises:
    assert_equal(
        _host("a b"),
        _refused("the param 'host' holds a space, which komira refuses in a host"),
    )
    assert_equal(
        _database("a b"),
        _refused(
            "the param 'database' holds a space, which komira refuses in a"
            " database name"
        ),
    )


def test_the_first_refused_character_is_named() raises:
    assert_equal(
        _host("a?b@c"),
        _refused("the param 'host' holds '?', which komira refuses in a host"),
    )


def test_a_host_that_starts_with_a_scheme_is_refused() raises:
    var expected = _refused(
        "the param 'host' starts with a URL scheme, which komira refuses in a"
        " host"
    )
    assert_equal(_host("postgres:5432"), expected)
    assert_equal(_host("a:b"), expected)
    assert_equal(_host("x1+y.z-w:"), expected)
    assert_equal(_host("Postgres:5432"), expected)
    assert_equal(_host("HTTPS:x"), expected)


def test_a_database_that_starts_with_a_scheme_is_refused() raises:
    var expected = _refused(
        "the param 'database' starts with a URL scheme, which komira refuses"
        " in a database name"
    )
    assert_equal(_database("postgres:shop"), expected)
    assert_equal(_database("a:b"), expected)


def test_a_colon_that_is_not_after_a_scheme_is_accepted() raises:
    assert_equal(_host("::1"), "<no error>")
    assert_equal(_host("1a:b"), "<no error>")
    assert_equal(_host("a_b:c"), "<no error>")
    assert_equal(_host("A_B:c"), "<no error>")
    assert_equal(_database("1shop:x"), "<no error>")
    assert_equal(_host("abc"), "<no error>")


def test_an_ipv6_host_that_starts_with_a_letter_is_accepted() raises:
    assert_equal(_host("fd00::1"), "<no error>")
    assert_equal(_host("fe80::1"), "<no error>")
    assert_equal(_host("abcd::1"), "<no error>")
    assert_equal(_host("abcd:0:0:0:0:0:0:1"), "<no error>")
    assert_equal(_host("FD00::1"), "<no error>")
    assert_equal(_database("a:b:c"), "<no error>")


def test_the_port_boundaries() raises:
    assert_equal(_error("h", 1, "d", "require"), "<no error>")
    assert_equal(_error("h", 65535, "d", "require"), "<no error>")
    assert_equal(
        _error("h", 0, "d", "require"),
        _refused("the param 'port' is 0, outside 1 to 65535"),
    )
    assert_equal(
        _error("h", 65536, "d", "require"),
        _refused("the param 'port' is 65536, outside 1 to 65535"),
    )
    assert_equal(
        _error("h", -1, "d", "require"),
        _refused("the param 'port' is -1, outside 1 to 65535"),
    )


def test_tls_must_be_verify_full_or_require() raises:
    var expected = _refused("the param 'tls' is neither 'verify-full' nor 'require'")
    assert_equal(_error("h", 5432, "d", ""), expected)
    assert_equal(_error("h", 5432, "d", "disable"), expected)
    assert_equal(_error("h", 5432, "d", "Require"), expected)
    assert_equal(_error("h", 5432, "d", "require "), expected)
    assert_equal(_error("h", 5432, "d", "verify-full"), "<no error>")
    assert_equal(_error("h", 5432, "d", "require"), "<no error>")


def test_checks_run_in_the_order_host_port_database_tls() raises:
    assert_equal(
        _error("", 0, "", ""), _refused("the param 'host' is empty")
    )
    assert_equal(
        _error("h", 0, "", ""),
        _refused("the param 'port' is 0, outside 1 to 65535"),
    )
    assert_equal(_error("h", 1, "", ""), _refused("the param 'database' is empty"))
    assert_equal(
        _error("h", 1, "d", ""),
        _refused("the param 'tls' is neither 'verify-full' nor 'require'"),
    )


def test_a_message_never_holds_the_refused_value() raises:
    var host = String("zq9host@xk7")
    var database = String("zq9db?xk7")
    var tls = String("zq9tls")
    assert_false("zq9" in _host(host))
    assert_false("zq9" in _database(database))
    assert_false("zq9" in _host("zq9:xk7"))
    assert_false("zq9" in _database("zq9:xk7"))
    assert_false("zq9" in _error("h", 5432, "d", tls))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
