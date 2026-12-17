# =============================================================================
# hostkeeper_hook tests: the table the updater writes for a step.
# =============================================================================
#
# What these tests hold, ported from the writing side of
# `crates/hostkeeper-hook/tests/contract.rs` and `src/params_tests.rs` of
# komira-ai/hostkeeper (each test names its Rust test):
#   * the reserved keys, their words, and the ceiling the updater adds;
#   * `to_toml`, byte for byte what Rust's `toml::to_string` writes: the keys
#     in byte order, dotted keys quoted, the forms of a string, integers,
#     booleans and floats, the empty table as the empty file;
#   * `validate`'s three refusals, each with its message word for word.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hostkeeper_hook.params import (
    _without_exponent,
    AFTER_FORCE_KEY,
    ARTIFACT_DIGEST_KEY,
    DRAIN_DEADLINE_KEY,
    PREVIOUS_RELEASE_KEY,
    PREVIOUS_VERSION_KEY,
    PROMOTION_CEILING_KEY,
    RUN_ID_KEY,
    SERVICE_KEY,
    STAGED_RELEASE_KEY,
    TARGET_VERSION_KEY,
    Params,
    ParamsError,
    ParamsErrorKind,
    Scalar,
    ScalarKind,
)


def _refusal(params: Params) -> Optional[ParamsError]:
    """What `validate` refuses `params` with; none when it accepts."""
    try:
        params.validate()
    except e:
        return Optional[ParamsError](e.copy())
    return None


def _toml_of(key: String, value: Scalar) -> String:
    var params = Params()
    params.insert(key, value)
    return params.to_toml()


def _text(value: String) -> Scalar:
    return Scalar.text(value.copy())


def _repeat(text: String, times: Int) -> String:
    var out = String()
    for _ in range(times):
        out += text
    return out^


# --- the reserved keys ---------------------------------------------------------


# contract.rs `the_reserved_key_carries_the_promotion_ceiling` (the writing
# side)
def test_the_reserved_key_carries_the_promotion_ceiling() raises:
    assert_equal(PROMOTION_CEILING_KEY, "updater.promotion_ceiling_secs")
    var written = Params().with_promotion_ceiling_secs(UInt64(900))
    var read = written.get(PROMOTION_CEILING_KEY)
    assert_true(Bool(read))
    assert_true(read.value() == Scalar.integer(Int64(900)))
    assert_equal(written.to_toml(), '"updater.promotion_ceiling_secs" = 900\n')
    # Everything survives a write, in byte order.
    var all = Params()
    all.insert("d", _text("t"))
    all.insert("c", Scalar.float(1.5))
    all.insert("b", Scalar.integer(Int64(5)))
    all.insert("a", Scalar.boolean(False))
    assert_equal(all.to_toml(), 'a = false\nb = 5\nc = 1.5\nd = "t"\n')
    assert_equal(Params().to_toml(), "")


# a ceiling that does not fit an Int64 is the largest Int64
def test_a_ceiling_past_the_largest_integer_is_the_largest_integer() raises:
    var params = Params().with_promotion_ceiling_secs(UInt64(18446744073709551615))
    assert_equal(
        params.to_toml(),
        '"updater.promotion_ceiling_secs" = 9223372036854775807\n',
    )
    var edge = Params().with_promotion_ceiling_secs(UInt64(9223372036854775807))
    assert_equal(
        edge.to_toml(),
        '"updater.promotion_ceiling_secs" = 9223372036854775807\n',
    )
    # setting it again replaces it
    var again = Params().with_promotion_ceiling_secs(
        UInt64(1)
    ).with_promotion_ceiling_secs(UInt64(2))
    assert_equal(again.to_toml(), '"updater.promotion_ceiling_secs" = 2\n')


# contract.rs `the_updater_tells_the_hook_which_releases_and_versions` (the
# keys and the file the updater writes)
def test_the_updater_tells_the_hook_which_releases_and_versions() raises:
    assert_equal(STAGED_RELEASE_KEY, "updater.staged_release")
    assert_equal(PREVIOUS_RELEASE_KEY, "updater.previous_release")
    assert_equal(TARGET_VERSION_KEY, "updater.target_version")
    assert_equal(PREVIOUS_VERSION_KEY, "updater.previous_version")
    assert_equal(ARTIFACT_DIGEST_KEY, "updater.artifact_digest")
    assert_equal(SERVICE_KEY, "updater.service")
    assert_equal(RUN_ID_KEY, "updater.run_id")
    assert_equal(DRAIN_DEADLINE_KEY, "updater.drain_deadline_unix")
    assert_equal(AFTER_FORCE_KEY, "updater.after_force")
    var update = Params()
    update.insert(STAGED_RELEASE_KEY, _text("/var/lib/updater/releases/s/abc"))
    update.insert(PREVIOUS_RELEASE_KEY, _text("/var/lib/updater/releases/s/def"))
    update.insert(TARGET_VERSION_KEY, _text("1.4.0"))
    update.insert(PREVIOUS_VERSION_KEY, _text("1.3.0"))
    assert_equal(
        update.to_toml(),
        String(
            '"updater.previous_release" = "/var/lib/updater/releases/s/def"\n',
            '"updater.previous_version" = "1.3.0"\n',
            '"updater.staged_release" = "/var/lib/updater/releases/s/abc"\n',
            '"updater.target_version" = "1.4.0"\n',
        ),
    )
    var none = Params()
    assert_false(Bool(none.get(STAGED_RELEASE_KEY)))
    assert_false(Bool(none.get(TARGET_VERSION_KEY)))


# maintenance_steps.rs `the_params_file_of_a_drain_carries_service_run_and_deadline`
# (the file the updater writes)
def test_the_params_file_of_a_drain_carries_service_run_and_deadline() raises:
    var params = Params()
    params.insert(SERVICE_KEY, _text("js-agent"))
    params.insert(RUN_ID_KEY, _text("run-7"))
    params.insert(DRAIN_DEADLINE_KEY, Scalar.integer(Int64(1800000000)))
    assert_equal(
        params.to_toml(),
        String(
            '"updater.drain_deadline_unix" = 1800000000\n',
            '"updater.run_id" = "run-7"\n',
            '"updater.service" = "js-agent"\n',
        ),
    )


# params_tests.rs `after_force_round_trips_through_the_file` (the writing side)
def test_after_force_round_trips_through_the_file() raises:
    var params = Params()
    params.insert(AFTER_FORCE_KEY, Scalar.boolean(True))
    assert_equal(params.to_toml(), '"updater.after_force" = true\n')
    var value = params.get(AFTER_FORCE_KEY)
    assert_true(Bool(value))
    assert_true(value.value().as_bool().value())
    assert_equal(
        _toml_of(AFTER_FORCE_KEY, Scalar.boolean(False)),
        '"updater.after_force" = false\n',
    )


# --- the table -----------------------------------------------------------------


# contract.rs `a_params_file_is_a_flat_table_of_scalars` (the writing side)
def test_a_table_holds_scalars_by_key_and_keeps_them_in_byte_order() raises:
    var params = Params()
    params.insert("promotion_bound_secs", Scalar.integer(Int64(900)))
    params.insert("verbose", Scalar.boolean(True))
    params.insert("ratio", Scalar.float(0.5))
    params.insert("name", _text("x"))
    params.insert("neg", Scalar.integer(Int64(-3)))
    assert_true(params.get("promotion_bound_secs").value() == Scalar.integer(Int64(900)))
    assert_true(params.get("verbose").value() == Scalar.boolean(True))
    assert_true(params.get("ratio").value() == Scalar.float(0.5))
    assert_true(params.get("name").value() == _text("x"))
    assert_false(Bool(params.get("absent")))
    assert_equal(
        params.to_toml(),
        String(
            "name = \"x\"\n",
            "neg = -3\n",
            "promotion_bound_secs = 900\n",
            "ratio = 0.5\n",
            "verbose = true\n",
        ),
    )
    # the same table, set in another order, is equal and writes the same
    var other = Params()
    other.insert("verbose", Scalar.boolean(True))
    other.insert("neg", Scalar.integer(Int64(-3)))
    other.insert("name", _text("x"))
    other.insert("ratio", Scalar.float(0.5))
    other.insert("promotion_bound_secs", Scalar.integer(Int64(900)))
    assert_true(params == other)
    assert_equal(params.to_toml(), other.to_toml())
    other.insert("neg", Scalar.integer(Int64(3)))
    assert_false(params == other)
    assert_true(Params() == Params())


def test_a_key_set_twice_is_written_once_with_the_last_value() raises:
    var params = Params()
    params.insert("k", Scalar.integer(Int64(1)))
    params.insert("k", Scalar.boolean(True))
    assert_equal(params.to_toml(), "k = true\n")
    assert_true(params.get("k").value().kind == ScalarKind.BOOL)


def test_the_scalars_read_back_by_their_kind() raises:
    var flag = Scalar.boolean(True)
    assert_true(flag.as_bool().value())
    assert_false(Bool(flag.as_integer()))
    assert_false(Bool(flag.as_float()))
    assert_false(Bool(flag.as_text()))
    var number = Scalar.integer(Int64(-4))
    assert_equal(number.as_integer().value(), Int64(-4))
    assert_false(Bool(number.as_bool()))
    var ratio = Scalar.float(2.5)
    assert_equal(ratio.as_float().value(), 2.5)
    assert_false(Bool(ratio.as_text()))
    var word = _text("w")
    assert_equal(word.as_text().value(), "w")
    assert_false(Bool(word.as_integer()))
    assert_true(flag != number)
    assert_true(Scalar.integer(Int64(1)) != Scalar.float(1.0))
    assert_equal(String(flag), "Bool(true)")
    assert_equal(String(number), "Integer(-4)")
    assert_equal(String(ratio), "Float(2.5)")
    assert_equal(String(word), 'Text("w")')
    assert_equal(String(ScalarKind.TEXT), "text")


# --- the keys ------------------------------------------------------------------


def test_a_key_is_bare_when_it_is_made_of_letters_digits_dash_and_underscore() raises:
    assert_equal(_toml_of("a", Scalar.integer(Int64(1))), "a = 1\n")
    assert_equal(_toml_of("Az09_-", Scalar.integer(Int64(1))), "Az09_- = 1\n")
    assert_equal(_toml_of("1", Scalar.integer(Int64(1))), "1 = 1\n")


def test_a_key_that_is_not_bare_is_quoted() raises:
    var one = Scalar.integer(Int64(1))
    # a dotted key is one key: quoted
    assert_equal(_toml_of("updater.x", one), '"updater.x" = 1\n')
    # empty
    assert_equal(_toml_of("", one), '"" = 1\n')
    # a space, a slash, a non-ASCII letter
    assert_equal(_toml_of("a b", one), '"a b" = 1\n')
    assert_equal(_toml_of("a/b", one), '"a/b" = 1\n')
    assert_equal(_toml_of("é", one), '"é" = 1\n')
    # a tab is escaped inside the quotes
    assert_equal(_toml_of("a\tb", one), '"a\\tb" = 1\n')
    # a double quote or a backslash moves the key to single quotes
    assert_equal(_toml_of('a"b', one), "'a\"b' = 1\n")
    assert_equal(_toml_of("a\\b", one), "'a\\b' = 1\n")
    # a single quote with a double quote, or a control character, needs the
    # escaped form
    assert_equal(_toml_of("a\"b'c", one), '"a\\"b\'c" = 1\n')
    assert_equal(_toml_of("a\nb", one), '"a\\nb" = 1\n')
    assert_equal(_toml_of(String("a", chr(1), "b"), one), '"a\\u0001b" = 1\n')


def test_the_keys_are_written_in_byte_order() raises:
    var params = Params()
    var one = Scalar.integer(Int64(1))
    params.insert("b", one)
    params.insert("a", one)
    params.insert("B", one)
    params.insert("_", one)
    params.insert("ab", one)
    params.insert("a.b", one)
    assert_equal(
        params.to_toml(),
        String(
            "B = 1\n",
            "_ = 1\n",
            "a = 1\n",
            "\"a.b\" = 1\n",
            "ab = 1\n",
            "b = 1\n",
        ),
    )


# --- the values ----------------------------------------------------------------


def test_a_string_is_written_in_the_first_form_of_the_toml_crate_that_fits() raises:
    # a basic string
    assert_equal(_toml_of("k", _text("x")), 'k = "x"\n')
    assert_equal(_toml_of("k", _text("")), 'k = ""\n')
    assert_equal(_toml_of("k", _text("é")), 'k = "é"\n')
    assert_equal(_toml_of("k", _text("a\tb")), 'k = "a\\tb"\n')
    # a literal string, for a double quote or a backslash
    assert_equal(_toml_of("k", _text('say "hi"')), "k = 'say \"hi\"'\n")
    assert_equal(_toml_of("k", _text("a\\b")), "k = 'a\\b'\n")
    # a multi-line basic string, for a line feed
    assert_equal(_toml_of("k", _text("a\nb")), 'k = """\na\nb"""\n')
    # a multi-line literal string, for a backslash with a single quote
    assert_equal(_toml_of("k", _text("a\\'b")), "k = '''a\\'b'''\n")
    # an escaped basic string, for a control character
    assert_equal(_toml_of("k", _text(String("a", chr(1), "b"))), 'k = "a\\u0001b"\n')
    assert_equal(_toml_of("k", _text(String("a", chr(127), "b"))), 'k = "a\\u007Fb"\n')
    assert_equal(_toml_of("k", _text("a\rb")), 'k = "a\\rb"\n')
    # a path, as the updater writes one
    assert_equal(
        _toml_of("k", _text("/var/lib/updater/x")), 'k = "/var/lib/updater/x"\n'
    )


def test_an_integer_is_written_in_decimal_and_a_boolean_as_a_word() raises:
    assert_equal(_toml_of("k", Scalar.integer(Int64(0))), "k = 0\n")
    assert_equal(_toml_of("k", Scalar.integer(Int64(-3))), "k = -3\n")
    assert_equal(
        _toml_of("k", Scalar.integer(Int64(9223372036854775807))),
        "k = 9223372036854775807\n",
    )
    assert_equal(_toml_of("k", Scalar.boolean(True)), "k = true\n")
    assert_equal(_toml_of("k", Scalar.boolean(False)), "k = false\n")


def test_a_float_is_written_with_a_fraction_and_the_shortest_digits() raises:
    assert_equal(_toml_of("k", Scalar.float(1.0)), "k = 1.0\n")
    assert_equal(_toml_of("k", Scalar.float(-3.0)), "k = -3.0\n")
    assert_equal(_toml_of("k", Scalar.float(0.0)), "k = 0.0\n")
    assert_equal(_toml_of("k", Scalar.float(0.5)), "k = 0.5\n")
    assert_equal(_toml_of("k", Scalar.float(1.5)), "k = 1.5\n")
    assert_equal(_toml_of("k", Scalar.float(0.1)), "k = 0.1\n")
    assert_equal(_toml_of("k", Scalar.float(123456.789)), "k = 123456.789\n")
    assert_equal(
        _toml_of("k", Scalar.float(1e21)), "k = 1000000000000000000000.0\n"
    )
    assert_equal(_toml_of("k", Scalar.float(1e-7)), "k = 0.0000001\n")
    assert_equal(
        _toml_of("k", Scalar.float(-2.5e-7)), "k = -0.00000025\n"
    )


def test_a_float_that_is_not_finite_is_written_as_a_word() raises:
    var zero = Float64(0.0)
    var infinity = Float64(1.0) / zero
    var not_a_number = zero / zero
    assert_equal(_toml_of("k", Scalar.float(infinity)), "k = inf\n")
    assert_equal(_toml_of("k", Scalar.float(-infinity)), "k = -inf\n")
    assert_equal(_toml_of("k", Scalar.float(not_a_number)), "k = nan\n")


# --- validate ------------------------------------------------------------------


# contract.rs `the_previous_release_and_version_go_together` (the updater's
# check before it writes the file)
def test_the_previous_release_and_version_go_together() raises:
    var params = Params()
    assert_false(Bool(_refusal(params)))
    params.insert(PREVIOUS_VERSION_KEY, _text("1.3.0"))
    var half = _refusal(params)
    assert_true(Bool(half))
    assert_true(half.value().kind == ParamsErrorKind.PREVIOUS_PAIR)
    assert_equal(
        String(half.value()),
        String(
            "updater.previous_release and updater.previous_version go ",
            "together: a first install has neither, an update both",
        ),
    )
    params.insert(PREVIOUS_RELEASE_KEY, _text("/r/def"))
    assert_false(Bool(_refusal(params)))
    # the other half
    var release = Params()
    release.insert(PREVIOUS_RELEASE_KEY, _text("/r/def"))
    var other = _refusal(release)
    assert_true(Bool(other))
    assert_true(other.value().kind == ParamsErrorKind.PREVIOUS_PAIR)


# contract.rs `the_release_paths_must_be_absolute` (the updater's check)
def test_the_release_paths_must_be_absolute() raises:
    var params = Params()
    params.insert(STAGED_RELEASE_KEY, _text("rel"))
    var staged = _refusal(params)
    assert_true(Bool(staged))
    assert_true(staged.value().kind == ParamsErrorKind.NOT_ABSOLUTE)
    assert_equal(staged.value().text, STAGED_RELEASE_KEY)
    assert_equal(
        String(staged.value()),
        'params key "updater.staged_release" must be an absolute path',
    )
    params.insert(STAGED_RELEASE_KEY, _text("/abs"))
    assert_false(Bool(_refusal(params)))
    # the previous release, with its version
    var previous = Params()
    previous.insert(PREVIOUS_VERSION_KEY, _text("1"))
    previous.insert(PREVIOUS_RELEASE_KEY, _text("relative/dir"))
    var refused = _refusal(previous)
    assert_true(Bool(refused))
    assert_true(refused.value().kind == ParamsErrorKind.NOT_ABSOLUTE)
    assert_equal(
        String(refused.value()),
        'params key "updater.previous_release" must be an absolute path',
    )
    # an empty path is not absolute
    var empty = Params()
    empty.insert(STAGED_RELEASE_KEY, _text(""))
    assert_true(Bool(_refusal(empty)))


# contract.rs `the_artifact_digest_is_sha256_and_64_lowercase_hex` (the
# updater's check)
def test_the_artifact_digest_is_sha256_and_64_lowercase_hex() raises:
    var good = "sha256:" + _repeat("0123456789abcdef", 4)
    var accepted = Params()
    accepted.insert(ARTIFACT_DIGEST_KEY, _text(good))
    assert_false(Bool(_refusal(accepted)))
    assert_false(Bool(_refusal(Params())))
    var bads = List[String]()
    bads.append("sha256:" + _repeat("a", 63))
    bads.append("sha256:" + _repeat("a", 65))
    bads.append("sha256:" + _repeat("A", 64))
    bads.append("sha512:" + _repeat("a", 64))
    bads.append(_repeat("a", 64))
    bads.append("")
    for bad in bads:
        var params = Params()
        params.insert(ARTIFACT_DIGEST_KEY, _text(bad))
        var refused = _refusal(params)
        assert_true(Bool(refused), bad)
        assert_true(refused.value().kind == ParamsErrorKind.BAD_DIGEST, bad)
        assert_equal(refused.value().text, bad)
    # the message quotes the digest
    var short = Params()
    short.insert(ARTIFACT_DIGEST_KEY, _text("sha256:aaa"))
    assert_equal(
        String(_refusal(short).value()),
        String(
            "updater.artifact_digest must be sha256: and 64 lowercase hex ",
            'digits, not "sha256:aaa"',
        ),
    )
    # a value that is not text is not a digest the check reads
    var number = Params()
    number.insert(ARTIFACT_DIGEST_KEY, Scalar.integer(Int64(5)))
    assert_false(Bool(_refusal(number)))


# the first refusal is the pair, then the digest, then the paths, as in the
# Rust function
def test_validate_refuses_in_the_order_of_the_rust_function() raises:
    var params = Params()
    params.insert(PREVIOUS_VERSION_KEY, _text("1"))
    params.insert(ARTIFACT_DIGEST_KEY, _text("bad"))
    params.insert(STAGED_RELEASE_KEY, _text("rel"))
    assert_true(_refusal(params).value().kind == ParamsErrorKind.PREVIOUS_PAIR)
    params.insert(PREVIOUS_RELEASE_KEY, _text("/p"))
    assert_true(_refusal(params).value().kind == ParamsErrorKind.BAD_DIGEST)
    params.insert(ARTIFACT_DIGEST_KEY, _text("sha256:" + _repeat("0", 64)))
    assert_true(_refusal(params).value().kind == ParamsErrorKind.NOT_ABSOLUTE)
    assert_equal(_refusal(params).value().text, STAGED_RELEASE_KEY)
    params.insert(STAGED_RELEASE_KEY, _text("/s"))
    assert_false(Bool(_refusal(params)))
    assert_true(
        ParamsError(ParamsErrorKind.PREVIOUS_PAIR, String())
        == ParamsError(ParamsErrorKind.PREVIOUS_PAIR, String())
    )
    assert_equal(String(ParamsErrorKind.BAD_DIGEST), "bad_digest")


def test_a_string_with_a_line_feed_and_a_backslash_with_a_single_quote_is_a_multi_line_literal() raises:
    assert_equal(
        _toml_of("k", _text("a\\'b\n")), "k = '''\na\\'b\n'''\n"
    )


def test_a_string_with_a_control_character_and_a_line_feed_is_a_multi_line_basic_string() raises:
    assert_equal(
        _toml_of("k", _text(String("a", chr(1), "\nb"))),
        String('k = """\n', "a\\u0001\nb", '"""', "\n"),
    )


def test_a_string_with_single_and_double_quotes_is_a_multi_line_basic_string_without_a_line_feed() raises:
    assert_equal(
        _toml_of("k", _text("it's \"x\"")),
        String('k = """', "it's ", '"x"', '"""', "\n"),
    )


def test_a_backspace_and_a_form_feed_are_escaped_by_letter() raises:
    assert_equal(
        _toml_of("k", _text(String("x", chr(8), "y"))), 'k = "x\\by"\n'
    )
    assert_equal(
        _toml_of("k", _text(String("x", chr(12), "y"))), 'k = "x\\fy"\n'
    )


def test_a_backslash_with_three_single_quotes_is_an_escaped_basic_string() raises:
    assert_equal(
        _toml_of("k", _text("a\\''' b")),
        String('k = "a', "\\\\", "'''", ' b"', "\n"),
    )


def test_a_backslash_with_three_single_quotes_and_a_line_feed_is_a_multi_line_basic_string() raises:
    assert_equal(
        _toml_of("k", _text("a\\'''\nb")),
        String('k = """\n', "a", "\\\\", "'''", "\n", "b", '"""', "\n"),
    )


def test_an_exponent_inside_the_digits_moves_the_point_into_them() raises:
    assert_equal(_without_exponent("1.2345e+02"), "123.45")


def test_every_kind_of_scalar_writes_its_name() raises:
    assert_equal(String(ScalarKind.BOOL), "bool")
    assert_equal(String(ScalarKind.INTEGER), "integer")
    assert_equal(String(ScalarKind.FLOAT), "float")
    assert_equal(String(ScalarKind.TEXT), "text")


def test_every_scalar_writes_as_rusts_debug_does() raises:
    assert_equal(String(Scalar.boolean(True)), "Bool(true)")
    assert_equal(String(Scalar.boolean(False)), "Bool(false)")
    assert_equal(String(Scalar.integer(Int64(-3))), "Integer(-3)")
    assert_equal(String(Scalar.float(1.5)), "Float(1.5)")
    assert_equal(String(_text("x")), 'Text("x")')


def test_every_kind_of_params_error_writes_its_name() raises:
    assert_equal(String(ParamsErrorKind.PREVIOUS_PAIR), "previous_pair")
    assert_equal(String(ParamsErrorKind.BAD_DIGEST), "bad_digest")
    assert_equal(String(ParamsErrorKind.NOT_ABSOLUTE), "not_absolute")


def test_params_errors_are_equal_only_in_kind_and_text() raises:
    var base = ParamsError(ParamsErrorKind.BAD_DIGEST, String("x"))
    assert_true(base == ParamsError(ParamsErrorKind.BAD_DIGEST, String("x")))
    assert_false(base == ParamsError(ParamsErrorKind.NOT_ABSOLUTE, String("x")))
    assert_false(base == ParamsError(ParamsErrorKind.BAD_DIGEST, String("y")))


def test_tables_are_equal_only_in_keys_and_values() raises:
    var one = Params()
    one.insert("a", Scalar.integer(Int64(1)))
    var same = Params()
    same.insert("a", Scalar.integer(Int64(1)))
    assert_true(one == same)
    var longer = Params()
    longer.insert("a", Scalar.integer(Int64(1)))
    longer.insert("b", Scalar.integer(Int64(1)))
    assert_false(one == longer)
    var other_key = Params()
    other_key.insert("b", Scalar.integer(Int64(1)))
    assert_false(one == other_key)
    var other_value = Params()
    other_value.insert("a", Scalar.integer(Int64(2)))
    assert_false(one == other_value)


def test_a_digest_with_a_character_outside_lowercase_hex_is_refused() raises:
    var bads = List[String]()
    bads.append("sha256:" + _repeat("a", 63) + "!")
    bads.append("sha256:" + _repeat("a", 63) + "g")
    bads.append("sha256:" + _repeat("a", 63) + "G")
    bads.append("sha256:" + _repeat("a", 63) + "`")
    for bad in bads:
        var params = Params()
        params.insert(ARTIFACT_DIGEST_KEY, _text(bad))
        var refused = _refusal(params)
        assert_true(Bool(refused), bad)
        assert_true(refused.value().kind == ParamsErrorKind.BAD_DIGEST, bad)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
