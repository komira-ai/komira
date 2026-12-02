# =============================================================================
# test_https_url_grammar.mojo -- the grammar of the record's URL members.
# =============================================================================
#
# `url`, `health_url` and `status_url` accept exactly the `https_url` grammar:
#   * `https://` in lowercase, then DNS labels of `a-z 0-9 -` (1 to 63, no `-`
#     at either end, the last starting with a letter), no IP literal, no
#     userinfo, no uppercase;
#   * an optional port 1 to 65535 with no leading zero;
#   * an optional path from `/` and an optional query from `?` of the
#     pattern's character classes (`%` alone is a path character; `#`, `@`,
#     white space and non-ASCII are not);
#   * at most 2048 characters.
# Each case below puts one URL in each of the three members of an otherwise
# valid record. An accepted URL is stored as sent; a refused one is
# `invalid_value` at the member's own pointer, with the schema's message. A URL
# with userinfo is the one exception: the credential scan runs before the
# schema and refuses it as `secret_value_refused`.
# =============================================================================

from std.testing import assert_equal

from app_record import (
    INVALID_VALUE,
    RecordError,
    SECRET_VALUE_REFUSED,
    parse_record,
)

comptime _HEAD: StaticString = (
    '{"name":"ledger","environment_id":"demo",'
    '"organization_id":"5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90",'
    '"display_name":"Ledger","description":"Expense reports and approvals.",'
    '"url":'
)
comptime _MID: StaticString = (
    ',"owner":{"person":"0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68"},'
    '"auth":{"credential_keys":[{"kty":"EC","crv":"P-256",'
    '"x":"f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU",'
    '"y":"x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0"}]},'
    '"notification_kinds":[{"name":"export_failed","default_severity":"error",'
    '"description":"A nightly export did not finish."}],'
    '"health_url":'
)
comptime _STATUS: StaticString = ',"status_url":'
comptime _TAIL: StaticString = (
    ',"settings":[{"name":"database_password_ref","type":"secret_ref",'
    '"required":true,"description":"The database password in the secret store."}]}'
)
comptime _OK_URL: StaticString = '"https://ledger.demo.example/"'
comptime _MESSAGE: StaticString = "the member must be an https URL with a DNS host, at most 2048 characters"



def _https(host: String) -> String:
    # A URL of a host built from parts: the grammar probes whose hosts
    # cannot sit under a reserved example name (a last label of 63, one that
    # starts with a digit, a non-ASCII letter).
    return "https://" + host

def _members() -> List[String]:
    var out = List[String]()
    out.append(String("url"))
    out.append(String("health_url"))
    out.append(String("status_url"))
    return out^


def _rep(piece: String, n: Int) -> String:
    var s = String("")
    for _ in range(n):
        s += piece
    return s^


# The record with `json` (already JSON text) as the value of `member` and a
# valid URL in the other two.
def _record(member: String, json: String) -> String:
    var url = String(_OK_URL)
    var health = String(_OK_URL)
    var status = String(_OK_URL)
    if member == "url":
        url = json.copy()
    elif member == "health_url":
        health = json.copy()
    else:
        status = json.copy()
    return String(_HEAD) + url + String(_MID) + health + String(_STATUS) + status + String(_TAIL)


def _quoted(s: String) -> String:
    return String('"') + s + String('"')


def _refusal(text: String) raises -> RecordError:
    var caught = Optional[RecordError]()
    try:
        _ = parse_record(text)
    except e:
        caught = Optional[RecordError](e.copy())
    if not caught:
        raise Error("the record was accepted")
    return caught.take()


def _accepted(url: String) raises:
    var members = _members()
    for i in range(len(members)):
        var r = parse_record(_record(members[i], _quoted(url)))
        if members[i] == "url":
            assert_equal(r.url, url)
        elif members[i] == "health_url":
            assert_equal(r.health_url, url)
        else:
            assert_equal(r.status_url.value(), url)


def _refused_json(json: String) raises:
    var members = _members()
    for i in range(len(members)):
        var e = _refusal(_record(members[i], json))
        assert_equal(e.code, String(INVALID_VALUE))
        assert_equal(e.field, String("/") + members[i])
        assert_equal(e.message, String(_MESSAGE))


# `url` is the URL's text without JSON escapes.
def _refused(url: String) raises:
    _refused_json(_quoted(url))


def _refused_as_credential(url: String) raises:
    var members = _members()
    for i in range(len(members)):
        var e = _refusal(_record(members[i], _quoted(url)))
        assert_equal(e.code, String(SECRET_VALUE_REFUSED))
        assert_equal(e.field, String("/") + members[i])


def test_hosts_of_dns_labels_are_accepted() raises:
    _accepted("https://a.example")
    _accepted("https://ledger.demo.example/")
    _accepted("https://localhost")
    _accepted("https://example")
    _accepted("https://a-b.c-d.example")
    _accepted("https://a--b.example")
    _accepted("https://x9.example")


def test_non_last_label_may_start_with_a_digit() raises:
    _accepted("https://1a.example")
    _accepted("https://1.2.example")
    _accepted("https://0.example/x")


def test_label_of_63_characters_is_accepted_and_64_is_refused() raises:
    _accepted("https://" + _rep("a", 63) + ".example")
    _accepted(_https("x." + _rep("a", 63)))
    _accepted(_https("a" + _rep("-", 61) + "a.example"))
    _refused("https://" + _rep("a", 64) + ".example")
    _refused(_https("x." + _rep("a", 64)))
    _refused(_https("a" + _rep("-", 62) + "a.example"))


def test_label_may_not_start_or_end_with_a_hyphen() raises:
    _refused("https://-a.example")
    _refused("https://a-.example")
    _refused("https://a.-b.example")
    _refused("https://a.b-.example")
    _refused("https://-.example")
    _refused("https://-.example")


def test_empty_label_and_trailing_dot_are_refused() raises:
    _refused("https://")
    _refused("https:///path")
    _refused("https://.example")
    _refused("https://a..example")
    _refused("https://h.example.")
    _refused("https://h.example./x")
    _refused("https://h.example.:8443")


def test_ip_literals_and_digit_leading_last_label_are_refused() raises:
    _refused("https://192.0.2.1")
    _refused("https://192.0.2.1:8443/x")
    _refused(_https("a.1example"))
    _refused(_https("a.example.1"))
    _refused("https://1")
    _refused("https://[::1]")
    _refused("https://[::1]:8443")


def test_uppercase_and_non_ascii_hosts_are_refused() raises:
    _refused("https://H.example")
    _refused("https://h.Example")
    _refused("https://h.EXAMPLE/x")
    _refused("https://h_x.example")
    _refused(_https("ex" + String(chr(0xE4)) + "mple.example"))
    _refused("https://" + String(chr(0x4F8B)) + ".example")


def test_scheme_must_be_lowercase_https() raises:
    _refused("http://h.example")
    _refused("HTTPS://h.example")
    _refused("Https://h.example")
    _refused("ftp://h.example")
    _refused("https:/h.example")
    _refused("https//h.example")
    _refused("h.example")
    _refused("//h.example")
    _refused("")
    _refused(" https://h.example")
    _refused("https://h.example ")


def test_port_1_and_65535_are_accepted() raises:
    _accepted("https://h.example:1")
    _accepted("https://h.example:9")
    _accepted("https://h.example:80")
    _accepted("https://h.example:8443/x")
    _accepted("https://h.example:10000")
    _accepted("https://h.example:65534")
    _accepted("https://h.example:65535")
    _accepted("https://h.example:65535/x?y=1")
    _accepted("https://h.example:8443?y=1")


def test_port_out_of_range_or_malformed_is_refused() raises:
    _refused("https://h.example:0")
    _refused("https://h.example:65536")
    _refused("https://h.example:99999")
    _refused("https://h.example:080")
    _refused("https://h.example:00080")
    _refused("https://h.example:")
    _refused("https://h.example:/x")
    _refused("https://h.example:123456")
    _refused("https://h.example:100000")
    _refused("https://h.example:80a")
    _refused("https://h.example:8080:8080")
    _refused("https://h.example:-1")


def test_path_accepts_every_allowed_punctuation_character() raises:
    _accepted("https://h.example/")
    _accepted("https://h.example/AbZ09")
    _accepted("https://h.example/._~!$&'()*+,;=:/%-")
    _accepted("https://h.example//a//b/")
    _accepted("https://h.example/a/b.c/d-e_f~g")


def test_percent_alone_in_a_path_or_query_is_accepted() raises:
    _accepted("https://h.example/100%")
    _accepted("https://h.example/%")
    _accepted("https://h.example/%zz")
    _accepted("https://h.example/a?b=%")


def test_query_accepts_question_mark_and_slash() raises:
    _accepted("https://h.example?")
    _accepted("https://h.example/?")
    _accepted("https://h.example?a=b")
    _accepted("https://h.example/p?a=b/c?d")
    _accepted("https://h.example?a?b?c")
    _accepted("https://h.example/p?q=1&r=/x?")
    _accepted("https://h.example?._~!$&'()*+,;=:/?%-")


def test_fragment_is_refused() raises:
    _refused("https://h.example#x")
    _refused("https://h.example/#x")
    _refused("https://h.example/p#")
    _refused("https://h.example/p?a=b#c")


def test_white_space_in_a_url_is_refused() raises:
    _refused("https://h.example/a b")
    _refused("https://example .example")
    _refused("https://h.example/?a b")
    _refused("https://h.example/a" + String(chr(0xA0)) + "b")
    _refused_json('"https://h.example/a\\tb"')
    _refused_json('"https://h.example/a\\nb"')


def test_characters_outside_the_path_and_query_classes_are_refused() raises:
    _refused_json('"https://h.example/a\\"b"')
    _refused_json('"https://h.example/?a\\"b"')
    _refused_json('"https://h.example/a\\\\b"')
    _refused("https://h.example/a<b")
    _refused("https://h.example/a>b")
    _refused("https://h.example/a^b")
    _refused("https://h.example/a|b")
    _refused("https://h.example/a{b}")
    _refused("https://h.example/a[b]")
    _refused("https://h.example/a`b")
    _refused("https://h.example/?a^b")
    _refused("https://h.example/?a<b")
    _refused("https://h.example/" + String(chr(0xE9)))
    _refused("https://h.example/?" + String(chr(0x4F8B)))


def test_at_sign_after_the_host_is_refused_as_an_invalid_value() raises:
    _refused("https://h.example/a@b")
    _refused("https://h.example?a=b@c")
    _refused("https://h.example:8443/@")


def test_userinfo_is_refused_as_a_credential() raises:
    _refused_as_credential("https://u@h.example")
    _refused_as_credential("https://u:p@h.example/x")
    _refused_as_credential("https://u@h.example:8443")
    _refused_as_credential("HTTPS://u@h.example")


def test_url_of_2048_characters_is_accepted_and_2049_is_refused() raises:
    var prefix = String("https://a.example/")
    assert_equal(prefix.byte_length(), 18)
    var longest = prefix + _rep("a", 2048 - 18)
    assert_equal(longest.byte_length(), 2048)
    _accepted(longest)
    _accepted(String("https://a.example?") + _rep("a", 2048 - 18))
    _refused(longest + "a")
    _refused(String("https://a.example?") + _rep("a", 2049 - 18))


def test_url_that_is_not_a_string_is_refused() raises:
    _refused_json("5")
    _refused_json("null")
    _refused_json("true")
    _refused_json('["https://h.example"]')
    _refused_json('{"url":"https://h.example"}')


def test_refusal_text_never_repeats_the_url() raises:
    var e = _refusal(_record("url", '"https://marker-host.EXAMPLE/marker-path"'))
    assert_equal(e.code, String(INVALID_VALUE))
    assert_equal(e.field, String("/url"))
    assert_equal(e.message, String(_MESSAGE))
    assert_equal(String(e), "invalid_value at /url: " + String(_MESSAGE))


def main() raises:
    test_hosts_of_dns_labels_are_accepted()
    test_non_last_label_may_start_with_a_digit()
    test_label_of_63_characters_is_accepted_and_64_is_refused()
    test_label_may_not_start_or_end_with_a_hyphen()
    test_empty_label_and_trailing_dot_are_refused()
    test_ip_literals_and_digit_leading_last_label_are_refused()
    test_uppercase_and_non_ascii_hosts_are_refused()
    test_scheme_must_be_lowercase_https()
    test_port_1_and_65535_are_accepted()
    test_port_out_of_range_or_malformed_is_refused()
    test_path_accepts_every_allowed_punctuation_character()
    test_percent_alone_in_a_path_or_query_is_accepted()
    test_query_accepts_question_mark_and_slash()
    test_fragment_is_refused()
    test_white_space_in_a_url_is_refused()
    test_characters_outside_the_path_and_query_classes_are_refused()
    test_at_sign_after_the_host_is_refused_as_an_invalid_value()
    test_userinfo_is_refused_as_a_credential()
    test_url_of_2048_characters_is_accepted_and_2049_is_refused()
    test_url_that_is_not_a_string_is_refused()
    test_refusal_text_never_repeats_the_url()
    print("PASS app_record test_https_url_grammar")
