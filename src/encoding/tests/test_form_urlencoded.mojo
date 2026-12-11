# `application/x-www-form-urlencoded` (WHATWG URL Standard, section 5):
# the serializer's vectors (space as `+`, `+` as `%2B`, UTF-8 as upper-case
# percents), the GitHub authorize URL and token form of mopm's
# `service/lambda/fn_web_login/src/github_tests.rs`, the parser's vectors
# (the URL Standard's tests, `urlencoded-parser.any.js`), and bad percent
# sequences and bad UTF-8, which decode as the Rust `form_urlencoded` crate
# (1.2.2, over `percent-encoding` 2.3.2) decodes them: a `%` that two hex
# digits do not follow is kept as it is, and each maximal ill-formed UTF-8
# subsequence becomes one U+FFFD, as `String::from_utf8_lossy` writes it.
#
# Each expected name and value is written as the hex of its bytes, so the
# comparison is byte for byte; `_text` checks the ASCII vectors as text.

from encoding import (
    FormPair,
    form_urlencoded_decode,
    form_urlencoded_encode,
    hex_decode,
    hex_encode,
)

from std.testing import assert_equal, assert_true


def _p(var name: String, var value: String) -> FormPair:
    return FormPair(name^, value^)


def _hex(input: String, want: List[String]) raises:
    """`input` decodes to the pairs whose names and values, in turn, have the
    bytes `want` gives in hex."""
    _hex_of(form_urlencoded_decode(input), want, input)


def _hex_of(got: List[FormPair], want: List[String], label: String) raises:
    assert_equal(len(got) * 2, len(want), msg=label)
    for i in range(len(got)):
        assert_equal(hex_encode(got[i].name.as_bytes()), want[2 * i], msg=label)
        assert_equal(
            hex_encode(got[i].value.as_bytes()), want[2 * i + 1], msg=label
        )


def _raw(input_hex: String, want: List[String]) raises:
    """The bytes `input_hex` gives decode as `_hex` says."""
    var input = hex_decode(input_hex)
    _hex_of(form_urlencoded_decode(Span(input)), want, input_hex)


def _text(input: String, want: List[String]) raises:
    """`input` decodes to the pairs whose names and values, in turn, are
    `want`."""
    var got = form_urlencoded_decode(input)
    assert_equal(len(got) * 2, len(want), msg=input)
    for i in range(len(got)):
        assert_equal(got[i].name, want[2 * i], msg=input)
        assert_equal(got[i].value, want[2 * i + 1], msg=input)


# --- The serializer -----------------------------------------------------------


def test_space_is_plus_and_plus_is_percent_2b() raises:
    var pairs: List[FormPair] = [_p("a b", "c+d")]
    assert_equal(form_urlencoded_encode(pairs), "a+b=c%2Bd")


def test_non_ascii_is_its_utf8_bytes_as_upper_case_percents() raises:
    var pairs: List[FormPair] = [_p("é", "💩")]
    assert_equal(form_urlencoded_encode(pairs), "%C3%A9=%F0%9F%92%A9")


def test_only_alphanumerics_and_star_hyphen_dot_underscore_are_kept() raises:
    # `~` is unreserved in RFC 3986 but not in the URL Standard's set.
    var pairs: List[FormPair] = [_p("*-._", "~!'()")]
    assert_equal(form_urlencoded_encode(pairs), "*-._=%7E%21%27%28%29")


def test_every_ascii_byte_serializes_as_the_url_standard_says() raises:
    var all = List[UInt8]()
    for i in range(128):
        all.append(UInt8(i))
    var pairs: List[FormPair] = [
        _p("ascii", String(unsafe_from_utf8=Span(all)))
    ]
    assert_equal(
        form_urlencoded_encode(pairs),
        "ascii=%00%01%02%03%04%05%06%07%08%09%0A%0B%0C%0D%0E%0F"
        "%10%11%12%13%14%15%16%17%18%19%1A%1B%1C%1D%1E%1F"
        "+%21%22%23%24%25%26%27%28%29*%2B%2C-.%2F0123456789"
        "%3A%3B%3C%3D%3E%3F%40ABCDEFGHIJKLMNOPQRSTUVWXYZ%5B%5C%5D%5E_"
        "%60abcdefghijklmnopqrstuvwxyz%7B%7C%7D%7E%7F",
    )


def test_the_separators_inside_a_name_or_value_are_escaped() raises:
    var pairs: List[FormPair] = [_p("=&%", "+"), _p("", "\0")]
    assert_equal(form_urlencoded_encode(pairs), "%3D%26%25=%2B&=%00")


def test_empty_names_and_values_keep_their_equals_signs() raises:
    var none = List[FormPair]()
    assert_equal(form_urlencoded_encode(none), "")
    var one: List[FormPair] = [_p("", "")]
    assert_equal(form_urlencoded_encode(one), "=")
    var two: List[FormPair] = [_p("", ""), _p("", "")]
    assert_equal(form_urlencoded_encode(two), "=&=")


def test_the_github_authorize_url_is_the_one_of_github_tests_rs() raises:
    # mopm `service/lambda/fn_web_login/src/github.rs` `authorize_url`,
    # held by `the_authorize_url_asks_for_read_user_with_the_s256_challenge_
    # and_the_exact_redirect_uri` in `github_tests.rs`.
    var pairs: List[FormPair] = [
        _p("client_id", "Ov23liFakeClientId00"),
        _p("redirect_uri", "https://mopm.test/api/v2/auth/web/callback"),
        _p("scope", "read:user"),
        _p("state", "state-1"),
        _p("code_challenge", "challenge-1"),
        _p("code_challenge_method", "S256"),
        _p("prompt", "select_account"),
    ]
    assert_equal(
        "https://github.com/login/oauth/authorize?"
        + form_urlencoded_encode(pairs),
        "https://github.com/login/oauth/authorize?client_id=Ov23liFakeClientId00"
        "&redirect_uri=https%3A%2F%2Fmopm.test%2Fapi%2Fv2%2Fauth%2Fweb%2Fcallback"
        "&scope=read%3Auser&state=state-1&code_challenge=challenge-1"
        "&code_challenge_method=S256&prompt=select_account",
    )


def test_the_github_token_form_is_the_one_of_github_tests_rs() raises:
    # mopm `github.rs` `exchange_code`, held by `the_token_request_is_the_
    # form_github_documents_with_the_secret_and_the_verifier`.
    var pairs: List[FormPair] = [
        _p("client_id", "Ov23liFakeClientId00"),
        _p("client_secret", "fake-client-secret-0123456789"),
        _p("code", "the code&"),
        _p("redirect_uri", "https://mopm.test/api/v2/auth/web/callback"),
        _p("code_verifier", "the-verifier"),
    ]
    assert_equal(
        form_urlencoded_encode(pairs),
        "client_id=Ov23liFakeClientId00"
        "&client_secret=fake-client-secret-0123456789&code=the+code%26"
        "&redirect_uri=https%3A%2F%2Fmopm.test%2Fapi%2Fv2%2Fauth%2Fweb%2Fcallback"
        "&code_verifier=the-verifier",
    )


# --- The parser: pairs --------------------------------------------------------


def test_pairs_split_at_ampersands_and_the_first_equals_sign() raises:
    _text("", List[String]())
    _text("test", ["test", ""])
    _text("a=b", ["a", "b"])
    _text("a=", ["a", ""])
    _text("=b", ["", "b"])
    _text("=", ["", ""])
    _text("a==a", ["a", "=a"])
    _text("a=b&c=d", ["a", "b", "c", "d"])
    _text("a&b&c", ["a", "", "b", "", "c", ""])


def test_empty_pieces_between_ampersands_are_skipped() raises:
    _text("&", List[String]())
    _text("&a", ["a", ""])
    _text("a&", ["a", ""])
    _text("a=b&c=d&", ["a", "b", "c", "d"])
    _text("&&&a=b&&&&c=d&", ["a", "b", "c", "d"])


def test_a_repeated_name_is_kept_in_order() raises:
    _text("a&a", ["a", "", "a", ""])
    _text("a=a&a=b&a=c", ["a", "a", "a", "b", "a", "c"])


def test_plus_is_space_and_percent_2b_is_plus() raises:
    _text("a=a+b+c+d", ["a", "a b c d"])
    _text("+=+", [" ", " "])
    _text("%2B=%2b", ["+", "+"])
    _text("%61+%4d%4D=", ["a MM", ""])
    _text("%00=%7F", ["\0", "\x7f"])


def test_the_string_and_the_bytes_decode_alike() raises:
    var s = String("a=%C3%A9&b+c=%")
    var from_string = form_urlencoded_decode(s)
    var from_bytes = form_urlencoded_decode(s.as_bytes())
    assert_equal(len(from_string), 2)
    assert_equal(len(from_bytes), 2)
    for i in range(2):
        assert_true(from_string[i] == from_bytes[i], msg=String(i))
    assert_true(from_string[0] == _p("a", "é"))
    assert_true(from_string[1] == _p("b c", "%"))
    assert_true(not (from_string[0] == from_string[1]))
    assert_true(not (_p("a", "x") == _p("a", "y")))


# --- The parser: bad percent sequences ---------------------------------------


def test_a_percent_without_two_hex_digits_is_kept() raises:
    _text("%=a", ["%", "a"])
    _text("%a=a", ["%a", "a"])
    _text("%a_=a", ["%a_", "a"])
    _text("id=0&value=%", ["id", "0", "value", "%"])
    _text("b=%2sf%2a", ["b", "%2sf*"])
    _text("b=%2%2af%2a", ["b", "%2*f*"])
    _text("b=%%2a", ["b", "%*"])
    # `+` becomes a space before the percents are read, so it is never a
    # hex digit.
    _text("%2+", ["%2 ", ""])
    _text("%+1", ["% 1", ""])


def _hex_digit(b: Int) -> Int:
    """The value of the hex digit `b` (either case), or -1."""
    if b >= 0x30 and b <= 0x39:
        return b - 0x30
    if b >= 0x41 and b <= 0x46:
        return b - 0x41 + 10
    if b >= 0x61 and b <= 0x66:
        return b - 0x61 + 10
    return -1


def _byte_hex(v: Int) -> String:
    var one = List[UInt8]()
    one.append(UInt8(v))
    return hex_encode(one)


def _name_of(var input: List[UInt8], label: String) raises -> String:
    """The hex of the name of the one pair `input` decodes to, which has an
    empty value."""
    var got = form_urlencoded_decode(Span(input))
    assert_equal(len(got), 1, msg=label)
    assert_equal(got[0].value, "", msg=label)
    return hex_encode(got[0].name.as_bytes())


def test_every_byte_as_the_first_digit_after_a_percent() raises:
    # `%`, the byte, `1`. A hex digit makes the byte `<digit>1`, which past
    # 0x7F is one U+FFFD alone; any other byte keeps the `%`, and a byte past
    # ASCII is then one U+FFFD.
    for b in range(256):
        if b == 0x26 or b == 0x3D:
            continue  # `&` and `=` split the input: see below.
        var input: List[UInt8] = [0x25, UInt8(b), 0x31]
        var want: String
        var digit = _hex_digit(b)
        if digit >= 0 and digit < 8:
            want = _byte_hex(digit * 16 + 1)
        elif digit >= 8:
            want = "efbfbd"
        elif b >= 0x80:
            want = "25efbfbd31"
        elif b == 0x2B:  # `+` is a space.
            want = "252031"
        else:
            want = hex_encode(input)
        assert_equal(_name_of(input^, String(b)), want, msg=String(b))
    _text("%&1", ["%", "", "1", ""])
    _text("%=1", ["%", "1"])


def test_every_byte_as_the_second_digit_after_a_percent() raises:
    # `%4` then the byte: a hex digit makes the ASCII byte 0x40 to 0x4F.
    for b in range(256):
        if b == 0x26 or b == 0x3D:
            continue  # `&` and `=` split the input: see below.
        var input: List[UInt8] = [0x25, 0x34, UInt8(b)]
        var want: String
        var digit = _hex_digit(b)
        if digit >= 0:
            want = _byte_hex(0x40 + digit)
        elif b >= 0x80:
            want = "2534efbfbd"
        elif b == 0x2B:  # `+` is a space.
            want = "253420"
        else:
            want = hex_encode(input)
        assert_equal(_name_of(input^, String(b)), want, msg=String(b))
    _text("%4&", ["%4", ""])
    _text("%4=", ["%4", ""])


# --- The parser: bad UTF-8, as `String::from_utf8_lossy` replaces it --------


def test_well_formed_utf8_is_kept() raises:
    _hex("%EF%BB%BFtest=%EF%BB%BF", ["efbbbf74657374", "efbbbf"])
    _hex("%EF%BF%BF=%EF%BF%BF", ["efbfbf", "efbfbf"])
    _hex("%C3%A9=%c3%a9", ["c3a9", "c3a9"])
    _hex("%DF%BF", ["dfbf", ""])
    _hex("%E0%A0%80", ["e0a080", ""])
    _hex("%EC%BF%BF", ["ecbfbf", ""])
    _hex("%ED%9F%BF", ["ed9fbf", ""])
    _hex("%EE%80%80", ["ee8080", ""])
    _hex("%F0%9F%98%80", ["f09f9880", ""])
    _hex("%F3%BF%BF%BF", ["f3bfbfbf", ""])
    _hex("%F4%8F%BF%BF", ["f48fbfbf", ""])
    _text("†&†=x", ["†", "", "†", "x"])


def test_a_byte_that_starts_no_sequence_is_one_replacement() raises:
    _hex("%80", ["efbfbd", ""])
    _hex("%BF%80", ["efbfbdefbfbd", ""])
    _hex("%C0%AF", ["efbfbdefbfbd", ""])
    _hex("%C1%BF", ["efbfbdefbfbd", ""])
    _hex("%F5", ["efbfbd", ""])
    _hex("%FE%FF", ["efbfbdefbfbd", ""])
    _hex("%FF%FE", ["efbfbdefbfbd", ""])


def test_a_second_byte_out_of_its_lead_bytes_range() raises:
    # Overlong (E0, F0), surrogate (ED) and past U+10FFFF (F4): the lead byte
    # is one replacement and each byte after it is read again on its own.
    _hex("%E0%80%80", ["efbfbdefbfbdefbfbd", ""])
    _hex("%ED%A0%80", ["efbfbdefbfbdefbfbd", ""])
    _hex("%F0%80", ["efbfbdefbfbd", ""])
    _hex("%F0%8F%BF%BF", ["efbfbdefbfbdefbfbdefbfbd", ""])
    _hex("%F4%90%80%80", ["efbfbdefbfbdefbfbdefbfbd", ""])
    _hex("%C2x", ["efbfbd78", ""])
    _hex("%C2%7F", ["efbfbd7f", ""])
    _hex("%C2%C0", ["efbfbdefbfbd", ""])
    _hex("%E2A", ["efbfbd41", ""])


def test_a_sequence_cut_short_is_one_replacement() raises:
    # The bytes read so far are one replacement, at the end of the input or
    # before a byte that does not continue the sequence.
    _hex("%C2", ["efbfbd", ""])
    _hex("%E1%80", ["efbfbd", ""])
    _hex("%E2%82", ["efbfbd", ""])
    _hex("%E2%82A", ["efbfbd41", ""])
    _hex("%E2%82%C0", ["efbfbdefbfbd", ""])
    _hex("%F0%9F%98", ["efbfbd", ""])
    _hex("%F0%9F%98A", ["efbfbd41", ""])
    _hex("%F0%9F%98%C0", ["efbfbdefbfbd", ""])
    _hex("%F1%80%80", ["efbfbd", ""])
    _text(
        "_charset_=windows-1252&test=%C2x",
        ["_charset_", "windows-1252", "test", "�x"],
    )


def test_raw_bytes_that_are_not_utf8_are_replaced_too() raises:
    # The input is bytes (API Gateway's raw query string): bytes that were
    # never percent-encoded are read the same way.
    _raw("ff3de282", ["efbfbd", "efbfbd"])
    _raw("e282ac3dc3", ["e282ac", "efbfbd"])
    _raw("61f09f9880623deda080", ["61f09f988062", "efbfbdefbfbdefbfbd"])


# --- Round trips --------------------------------------------------------------


def test_what_the_serializer_writes_the_parser_reads_back() raises:
    var pairs: List[FormPair] = [
        _p("a b", "c+d"),
        _p("=&%", "%2B"),
        _p("", ""),
        _p("é💩", "\0\x7f~"),
        _p("a", "a"),
        _p("a", "b"),
    ]
    var back = form_urlencoded_decode(form_urlencoded_encode(pairs))
    assert_equal(len(back), len(pairs))
    for i in range(len(pairs)):
        assert_true(back[i] == pairs[i], msg=String(i))


def main() raises:
    test_space_is_plus_and_plus_is_percent_2b()
    test_non_ascii_is_its_utf8_bytes_as_upper_case_percents()
    test_only_alphanumerics_and_star_hyphen_dot_underscore_are_kept()
    test_every_ascii_byte_serializes_as_the_url_standard_says()
    test_the_separators_inside_a_name_or_value_are_escaped()
    test_empty_names_and_values_keep_their_equals_signs()
    test_the_github_authorize_url_is_the_one_of_github_tests_rs()
    test_the_github_token_form_is_the_one_of_github_tests_rs()
    test_pairs_split_at_ampersands_and_the_first_equals_sign()
    test_empty_pieces_between_ampersands_are_skipped()
    test_a_repeated_name_is_kept_in_order()
    test_plus_is_space_and_percent_2b_is_plus()
    test_the_string_and_the_bytes_decode_alike()
    test_a_percent_without_two_hex_digits_is_kept()
    test_every_byte_as_the_first_digit_after_a_percent()
    test_every_byte_as_the_second_digit_after_a_percent()
    test_well_formed_utf8_is_kept()
    test_a_byte_that_starts_no_sequence_is_one_replacement()
    test_a_second_byte_out_of_its_lead_bytes_range()
    test_a_sequence_cut_short_is_one_replacement()
    test_raw_bytes_that_are_not_utf8_are_replaced_too()
    test_what_the_serializer_writes_the_parser_reads_back()
    print("test_form_urlencoded: OK")
