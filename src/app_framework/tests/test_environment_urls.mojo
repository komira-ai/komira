# =============================================================================
# test_environment_urls.mojo: the URL grammar of the four environment
#   settings, each refusal at its boundary, by its exact line.
# =============================================================================
#
# What each case holds:
# - an https URL of lowercase DNS labels, with an optional port and (except
#   for the issuer) a path, is accepted as written;
# - another scheme, a host label that is empty, too long, starts or ends
#   with `-`, holds an uppercase letter or an underscore, or a last label
#   that starts with a digit (an IP literal) are refused;
# - a port of 0, 65536, a leading zero, no digits or a letter is refused;
# - a query, a fragment, an `@`, a bad `%` escape or a trailing `/` is
#   refused; the issuer refuses any path; 2048 bytes pass, 2049 do not.
# =============================================================================

from std.testing import TestSuite, assert_equal

from app_framework import AppFlags, SettingDeclaration

comptime ISSUER = "https://login.demo.example"
comptime REGISTRY = "https://central.demo.example/registry"
comptime NOTIFY = "https://notify.demo.example"
comptime RELAY = "https://relay.demo.example:8443"


def _line(issuer: String, registry: String) -> List[String]:
    var out = List[String]()
    out.append(String("--issuer-url=") + issuer)
    out.append(String("--registry-url=") + registry)
    out.append(String("--notifications-url=") + NOTIFY)
    out.append(String("--relay-url=") + RELAY)
    return out^


def _issuer(url: String) -> String:
    var start = AppFlags.parse(
        _line(url, REGISTRY), List[SettingDeclaration](), version=String("1")
    )
    return start.stderr_line()


def _registry(url: String) -> String:
    var start = AppFlags.parse(
        _line(ISSUER, url), List[SettingDeclaration](), version=String("1")
    )
    return start.stderr_line()


def test_the_demo_urls_are_taken_as_written() raises:
    var start = AppFlags.parse(
        _line(ISSUER, REGISTRY), List[SettingDeclaration](), version=String("1")
    )
    var f = start.take_flags()
    assert_equal(f.issuer_url(), ISSUER)
    assert_equal(f.registry_url(), REGISTRY)
    assert_equal(f.notifications_url(), NOTIFY)
    assert_equal(f.relay_url(), RELAY)


def test_a_path_may_hold_the_rfc_3986_characters() raises:
    assert_equal(_registry("https://a.example/x-y.z_~:/[]!$&'()*+,;=%2Fq"), "")
    assert_equal(_registry("https://a.example/R%aF"), "")
    assert_equal(_registry("https://a.example/v1"), "")


def test_only_https_is_accepted() raises:
    var bad = "app_framework: --registry-url is not an https URL\n"
    assert_equal(_registry("http://central.demo.example"), bad)
    assert_equal(_registry("HTTPS://central.demo.example"), bad)
    assert_equal(_registry("central.demo.example"), bad)


def test_the_host_is_lowercase_dns_labels() raises:
    var bad = (
        "app_framework: --registry-url has no host of lowercase DNS labels"
        " (a-z, 0-9, -; the last label starting with a letter)\n"
    )
    assert_equal(_registry("https://a-b.c0.example"), "")
    assert_equal(_registry(String("https://") + String("a") * 63 + ".example"), "")
    assert_equal(_registry(String("https://") + String("a") * 64 + ".example"), bad)
    assert_equal(_registry("https://"), bad)
    assert_equal(_registry("https:///registry"), bad)
    assert_equal(_registry("https://a..example"), bad)
    assert_equal(_registry("https://.example"), bad)
    assert_equal(_registry("https://example."), bad)
    assert_equal(_registry("https://-a.example"), bad)
    assert_equal(_registry("https://a-.example"), bad)
    assert_equal(_registry("https://Central.demo.example"), bad)
    assert_equal(_registry("https://a_b.example"), bad)
    assert_equal(_registry("https://192.0.2.1"), bad)


def test_the_port_is_1_to_65535_without_a_leading_zero() raises:
    var bad = "app_framework: --registry-url has a port that is not 1 to 65535\n"
    assert_equal(_registry("https://a.example:1"), "")
    assert_equal(_registry("https://a.example:65535/registry"), "")
    assert_equal(_registry("https://a.example:65536"), bad)
    assert_equal(_registry("https://a.example:0"), bad)
    assert_equal(_registry("https://a.example:08443"), bad)
    assert_equal(_registry("https://a.example:"), bad)
    assert_equal(_registry("https://a.example:/x"), bad)
    assert_equal(_registry("https://a.example:84a3"), bad)
    assert_equal(_registry("https://a.example:123456"), bad)


def test_a_query_fragment_or_at_sign_is_refused() raises:
    var bad = (
        "app_framework: --registry-url has a query, a fragment, an @ or a"
        " character a URL path does not take\n"
    )
    assert_equal(_registry("https://a.example/registry?x=1"), bad)
    assert_equal(_registry("https://a.example/registry#top"), bad)
    assert_equal(_registry("https://a.example/u@registry"), bad)
    assert_equal(_registry("https://a.example/a\"b"), bad)
    assert_equal(_registry("https://a.example/a b"), bad)


def test_a_percent_needs_two_hex_digits() raises:
    var bad = (
        "app_framework: --registry-url has a % not followed by two hex digits\n"
    )
    assert_equal(_registry("https://a.example/a%2"), bad)
    assert_equal(_registry("https://a.example/a%zzb"), bad)
    assert_equal(_registry("https://a.example/a%2gb"), bad)
    assert_equal(_registry("https://a.example/a%"), bad)
    assert_equal(_registry("https://a.example/a%!!b"), bad)


def test_a_trailing_slash_is_refused() raises:
    var bad = "app_framework: --registry-url ends with /\n"
    assert_equal(_registry("https://a.example/"), bad)
    assert_equal(_registry("https://a.example/registry/"), bad)
    assert_equal(_registry("https://a.example:443/"), bad)


def test_the_issuer_has_no_path() raises:
    var bad = (
        "app_framework: --issuer-url has a path; the issuer is served at its"
        " root\n"
    )
    assert_equal(_issuer("https://login.demo.example:8443"), "")
    assert_equal(_issuer("https://login.demo.example/"), bad)
    assert_equal(_issuer("https://login.demo.example/login"), bad)


def test_2048_bytes_pass_and_2049_do_not() raises:
    var head = String("https://a.example/")
    var at_limit = head + String("p") * (2048 - head.byte_length())
    assert_equal(at_limit.byte_length(), 2048)
    assert_equal(_registry(at_limit), "")
    assert_equal(
        _registry(at_limit + "p"),
        "app_framework: --registry-url is longer than 2048 bytes\n",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
