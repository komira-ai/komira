# =============================================================================
# test_ipv6_literal_malformed.mojo
# =============================================================================
# A host with a `:` or a leading `[` claims to be an IPv6 literal, so one that
# does not parse is refused, never handed to getaddrinfo and never read as
# some other address. Each case below breaks one rule of the RFC 4291 text
# form (the same rules Rust's `Ipv6Addr` parser holds): the group count, the
# one `::`, the four hex digits of a group, the place and form of a dotted
# IPv4 tail, the brackets, and characters outside the grammar (a zone id
# among them). Hermetic: nothing here calls getaddrinfo.
# =============================================================================

from std.testing import TestSuite, assert_equal

from net.dns import parse_ip_literal, resolve_host


def _raised(host: String) -> String:
    """The message parse_ip_literal raised for `host`, or "" if it returned."""
    try:
        _ = parse_ip_literal(host)
    except e:
        return String(e)
    return String("")


def _assert_refused(host: String) raises:
    assert_equal(
        _raised(host), "dns: malformed IPv6 literal '" + host + "'"
    )


def test_wrong_group_count() raises:
    """Without `::` there are exactly eight groups; with it, at most seven,
    since `::` stands for at least one zero group."""
    _assert_refused("1:2:3:4:5:6:7")
    _assert_refused("1:2:3:4:5:6:7:8:9")
    _assert_refused("1::2:3:4:5:6:7:8")
    _assert_refused("1:2:3:4:5:6:7:8::")
    _assert_refused("::1:2:3:4:5:6:7:8")
    _assert_refused("1:2:3:4:5:6:7:192.0.2.4")
    _assert_refused("::1:2:3:4:5:6:192.0.2.4")


def test_more_than_one_compression() raises:
    _assert_refused("1::2::3")
    _assert_refused("::1::")
    _assert_refused(":::")
    _assert_refused("1:::2")


def test_stray_single_colon() raises:
    """A single `:` at either end, or two in a row beyond one `::`."""
    _assert_refused(":1")
    _assert_refused("1:")
    _assert_refused(":")
    _assert_refused(":1:2:3:4:5:6:7:8")
    _assert_refused("1:2:3:4:5:6:7:8:")


def test_group_digits() raises:
    """A group is one to four hex digits."""
    _assert_refused("12345::")
    _assert_refused("::00000")
    _assert_refused("::g")
    _assert_refused("2001:db8::x1")
    _assert_refused("::-1")
    _assert_refused("::+1")


def test_dotted_tail() raises:
    """A dotted IPv4 part comes last, is four decimal octets of at most 255,
    and an octet has no leading zero."""
    _assert_refused("192.0.2.4::")
    _assert_refused("::192.0.2.4:1")
    _assert_refused("::192.0.2")
    _assert_refused("::192.0.2.4.5")
    _assert_refused("::192.0.2.256")
    _assert_refused("::192.0.02.4")
    _assert_refused("::192..2.4")
    _assert_refused("::192.0.2.4.")
    _assert_refused("::192.0.2.a")
    _assert_refused("::1920.0.2.4")


def test_brackets() raises:
    """A bracketed host is `[`, an IPv6 address and `]`, nothing else."""
    _assert_refused("[")
    _assert_refused("[]")
    _assert_refused("[::1")
    _assert_refused("[::1]x")
    _assert_refused("[::1]:80")
    _assert_refused("[[::1]]")
    _assert_refused("[192.0.2.1]")
    _assert_refused("[db.example.com]")
    _assert_refused("::1]")


def test_characters_outside_the_grammar() raises:
    """A zone id, white space and a host name with a colon are refused, not
    looked up."""
    _assert_refused("fe80::1%eth0")
    _assert_refused("fe80::1%2")
    _assert_refused(" ::1")
    _assert_refused("::1 ")
    _assert_refused("db.example.com:5432")


def test_resolve_host_refuses_before_any_lookup() raises:
    """`resolve_host` refuses a malformed IPv6 literal with the parser's
    message rather than the resolver's."""
    var message = String()
    try:
        _ = resolve_host("2001:db8::g", UInt16(443))
    except e:
        message = String(e)
    assert_equal(message, "dns: malformed IPv6 literal '2001:db8::g'")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
