# =============================================================================
# test_app_flags.mojo: the app's command line. Each refusal is asserted by
#   its exact line and exit status 2, so a message that repeated a value, or
#   a refusal that let the app run, fails here.
# =============================================================================
#
# What each case holds:
# - the demo start line runs, and every getter returns its value;
# - each of the four environment settings missing stops the start, naming
#   its flag;
# - a bare word, a flag without `=`, an empty value, an unknown flag (an
#   underscore spelling too), a repeated flag, `--help=` with a value and a
#   value of the wrong type are each refused by name, never by value;
# - --help anywhere wins, then --version; both exit 0 with their text;
# - a required declared setting missing is refused; an optional one is none;
# - the declaration: a reserved name, a name twice, a bad name, a bad
#   description;
# - each value type at its boundaries, and the getters' type checks.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from app_framework import (
    AppFlags,
    AppStart,
    SettingDeclaration,
    SettingType,
    reserved_setting_names,
)

comptime ISSUER = "https://login.demo.example"
comptime REGISTRY = "https://login.demo.example"
comptime NOTIFY = "https://notify.demo.example"
comptime RELAY = "https://relay.demo.example"
comptime APP = "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"


def _args(*xs: String) -> List[String]:
    var out = List[String]()
    for i in range(len(xs)):
        out.append(xs[i])
    return out^


def _text(*parts: Int) -> String:
    # Text from its UTF-8 bytes, for control and non-ASCII characters.
    var b = List[UInt8]()
    for i in range(len(parts)):
        b.append(UInt8(parts[i]))
    return String(unsafe_from_utf8=Span(b))


def _e_acute() -> String:
    return _text(0xC3, 0xA9)


def _base() -> List[String]:
    return _args(
        String("--issuer-url=") + ISSUER,
        String("--registry-url=") + REGISTRY,
        String("--notifications-url=") + NOTIFY,
        String("--relay-url=") + RELAY,
    )


def _plus(var base: List[String], extra: String) -> List[String]:
    base.append(extra)
    return base^


def _without(base: List[String], prefix: String) -> List[String]:
    var out = List[String]()
    for i in range(len(base)):
        if not base[i].startswith(prefix):
            out.append(base[i])
    return out^


def _decl(
    name: String, kind: SettingType, required: Bool
) raises -> SettingDeclaration:
    return SettingDeclaration(
        name=name, kind=kind, required=required, description=String("what it is")
    )


def _ledger() raises -> List[SettingDeclaration]:
    var d = List[SettingDeclaration]()
    d.append(_decl("listen", SettingType.string(), True))
    d.append(_decl("database_url", SettingType.url(), True))
    d.append(_decl("database_password_ref", SettingType.secret_ref(), True))
    d.append(_decl("jobs_url", SettingType.url(), False))
    d.append(_decl("workers", SettingType.integer(), False))
    d.append(_decl("verbose", SettingType.boolean(), False))
    d.append(_decl("export_every", SettingType.duration(), False))
    return d^


def _ledger_args() -> List[String]:
    var a = _base()
    a.append(String("--app-id=") + APP)
    a.append(String("--credential-key-ref=store:ledger/credential-key"))
    a.append(String("--listen=0.0.0.0:8443"))
    a.append(String("--database-url=postgres://ledger@db.demo.example:5432/ledger"))
    a.append(String("--database-password-ref=store:ledger/database"))
    return a^


def _refusal(args: List[String], decl: List[SettingDeclaration]) -> String:
    var start = AppFlags.parse(args, decl, version=String("1.0.0"))
    if start.runs() or start.exit_status() != 2:
        return String("<not refused>")
    if start.stdout_text() != "":
        return String("<refusal wrote to stdout>")
    return start.stderr_line()


def _refused(args: List[String]) raises -> String:
    return _refusal(args, _ledger())


def _run(args: List[String]) raises -> AppFlags:
    var start = AppFlags.parse(args, _ledger(), version=String("1.0.0"))
    assert_true(start.runs(), start.stderr_line())
    assert_equal(start.exit_status(), 0)
    assert_equal(start.stdout_text(), "")
    assert_equal(start.stderr_line(), "")
    return start.take_flags()


def test_the_demo_start_line_runs_with_every_value() raises:
    var f = _run(_ledger_args())
    assert_equal(f.issuer_url(), ISSUER)
    assert_equal(f.registry_url(), REGISTRY)
    assert_equal(f.notifications_url(), NOTIFY)
    assert_equal(f.relay_url(), RELAY)
    assert_equal(f.app_id().to_hyphenated(), APP)
    assert_equal(f.credential_key_ref(), "store:ledger/credential-key")
    assert_equal(f.get_string("listen").value(), "0.0.0.0:8443")
    assert_equal(
        f.get_url("database_url").value(),
        "postgres://ledger@db.demo.example:5432/ledger",
    )
    assert_equal(
        f.get_secret_ref("database_password_ref").value(), "store:ledger/database"
    )
    # Optional settings left out are none, so the feature is off.
    assert_false(Bool(f.get_url("jobs_url")))
    assert_false(Bool(f.get_integer("workers")))
    assert_false(Bool(f.get_boolean("verbose")))
    assert_false(Bool(f.get_duration("export_every")))


def test_flags_may_come_in_any_order() raises:
    var a = _ledger_args()
    var r = List[String]()
    for i in range(len(a)):
        r.append(a[len(a) - 1 - i])
    var f = _run(r)
    assert_equal(f.relay_url(), RELAY)


def test_each_missing_environment_setting_stops_the_start() raises:
    var flags = List[String]()
    flags.append(String("--issuer-url"))
    flags.append(String("--registry-url"))
    flags.append(String("--notifications-url"))
    flags.append(String("--relay-url"))
    for i in range(len(flags)):
        var args = _without(_ledger_args(), flags[i] + "=")
        assert_equal(
            _refused(args),
            String("app_framework: missing required flag ") + flags[i] + "=\n",
        )


def test_no_flags_at_all_names_the_first_environment_setting() raises:
    assert_equal(
        _refusal(List[String](), List[SettingDeclaration]()),
        "app_framework: missing required flag --issuer-url=\n",
    )


def test_app_id_and_credential_key_ref_are_optional_on_the_line() raises:
    var f = _run(
        _without(_without(_ledger_args(), "--app-id="), "--credential-key-ref=")
    )
    var app_err = String("")
    try:
        _ = f.app_id()
    except e:
        app_err = String(e)
    assert_equal(app_err, "app_framework: --app-id is missing")
    var ref_err = String("")
    try:
        _ = f.credential_key_ref()
    except e:
        ref_err = String(e)
    assert_equal(ref_err, "app_framework: --credential-key-ref is missing")


def test_a_bare_word_is_named_by_its_position_not_its_text() raises:
    var a = _ledger_args()
    a.insert(1, String("hunter2"))
    assert_equal(
        _refused(a),
        "app_framework: unexpected argument 2 (flags are --name=value)\n",
    )


def test_a_flag_without_a_value_is_refused() raises:
    assert_equal(
        _refused(_plus(_ledger_args(), "--verbose")),
        "app_framework: flag --verbose has no value (write --verbose=VALUE)\n",
    )


def test_a_dashed_word_that_is_no_flag_name_is_named_by_position() raises:
    assert_equal(
        _refused(_plus(_ledger_args(), "--Secret")),
        "app_framework: unexpected argument 10 (flags are --name=value)\n",
    )
    assert_equal(
        _refused(_plus(_ledger_args(), "--Secret=x")),
        "app_framework: unknown flag at argument 10\n",
    )


def test_every_spelling_outside_the_flag_name_grammar_is_named_by_position() raises:
    var bare = "app_framework: unexpected argument 10 (flags are --name=value)\n"
    var unknown = "app_framework: unknown flag at argument 10\n"
    assert_equal(_refused(_plus(_ledger_args(), "--")), bare)
    assert_equal(_refused(_plus(_ledger_args(), "--a-")), bare)
    assert_equal(_refused(_plus(_ledger_args(), "--=x")), unknown)
    assert_equal(_refused(_plus(_ledger_args(), "--{x=1")), unknown)
    assert_equal(_refused(_plus(_ledger_args(), "--a--b=1")), unknown)
    assert_equal(_refused(_plus(_ledger_args(), "--a:b=1")), unknown)
    assert_equal(_refused(_plus(_ledger_args(), "--a{b=1")), unknown)
    assert_equal(_refused(_plus(_ledger_args(), "--a/b=1")), unknown)


def test_an_empty_value_is_refused() raises:
    assert_equal(
        _refused(_plus(_ledger_args(), "--jobs-url=")),
        "app_framework: flag --jobs-url is empty\n",
    )


def test_an_unknown_flag_is_refused_with_its_name_only() raises:
    assert_equal(
        _refused(_plus(_ledger_args(), "--colour=blue")),
        "app_framework: unknown flag --colour\n",
    )
    # The underscore spelling of a declared setting is not its flag.
    assert_equal(
        _refused(_plus(_ledger_args(), "--database_url=x:y")),
        "app_framework: unknown flag at argument 10\n",
    )
    # An http_auth flag is the library's to set, not the app's.
    assert_equal(
        _refused(_plus(_ledger_args(), "--issuer=https://other.example")),
        "app_framework: unknown flag --issuer\n",
    )


def test_a_repeated_flag_is_refused() raises:
    assert_equal(
        _refused(_plus(_ledger_args(), String("--relay-url=") + RELAY)),
        "app_framework: flag --relay-url is given more than once\n",
    )


def test_help_and_version_take_no_value() raises:
    assert_equal(
        _refused(_plus(_ledger_args(), "--help=yes")),
        "app_framework: flag --help takes no value\n",
    )
    assert_equal(
        _refused(_plus(_ledger_args(), "--version=1")),
        "app_framework: flag --version takes no value\n",
    )


def test_help_wins_anywhere_and_lists_every_flag() raises:
    var a = _args("hunter2", "--help", "--version")
    var start = AppFlags.parse(a, _ledger(), version=String("1.0.0"))
    assert_false(start.runs())
    assert_equal(start.exit_status(), 0)
    assert_equal(start.stderr_line(), "")
    assert_equal(
        start.stdout_text(),
        String("Flags:\n")
        + "  --issuer-url=URL  the login service's issuer (required)\n"
        + "  --registry-url=URL  the registry's base URL (required)\n"
        + "  --notifications-url=URL  the notification service's base URL"
        + " (required)\n"
        + "  --relay-url=URL  the relay's base URL (required)\n"
        + "  --app-id=UUID  the app's id, which Register returned\n"
        + "  --credential-key-ref=REF  where the app credential's private key"
        + " is in the secret store\n"
        + "  --help  print every flag and exit\n"
        + "  --version  print the version and exit\n"
        + "  --listen=TEXT  what it is (required)\n"
        + "  --database-url=URL  what it is (required)\n"
        + "  --database-password-ref=REF  what it is (required)\n"
        + "  --jobs-url=URL  what it is\n"
        + "  --workers=INTEGER  what it is\n"
        + "  --verbose=true|false  what it is\n"
        + "  --export-every=DURATION  what it is\n",
    )
    var taken = String("")
    try:
        _ = start.take_flags()
    except e:
        taken = String(e)
    assert_equal(
        taken, "app_framework: the command line holds no flags to run with"
    )


def test_version_prints_the_version() raises:
    var start = AppFlags.parse(
        _args("--unknown=1", "--version"), _ledger(), version=String("2.3.4")
    )
    assert_false(start.runs())
    assert_equal(start.exit_status(), 0)
    assert_equal(start.stdout_text(), "2.3.4\n")
    assert_equal(start.stderr_line(), "")


def test_flags_are_taken_once() raises:
    var start = AppFlags.parse(_ledger_args(), _ledger(), version=String("1"))
    _ = start.take_flags()
    var again = String("")
    try:
        _ = start.take_flags()
    except e:
        again = String(e)
    assert_equal(
        again, "app_framework: the command line holds no flags to run with"
    )


def test_a_missing_required_setting_is_refused() raises:
    assert_equal(
        _refused(_without(_ledger_args(), "--listen=")),
        "app_framework: missing required flag --listen=\n",
    )


def test_the_app_id_must_be_the_canonical_uuid() raises:
    var bad = "app_framework: --app-id is not a UUID in lowercase hyphenated form\n"
    var base = _without(_ledger_args(), "--app-id=")
    assert_equal(_refused(_plus(base.copy(), "--app-id=ledger")), bad)
    assert_equal(
        _refused(
            _plus(base.copy(), "--app-id=8C2D7E41-6A95-4F0B-B3D8-1E9A5C7F2B06")
        ),
        bad,
    )
    assert_equal(
        _refused(_plus(base.copy(), "--app-id=8c2d7e416a954f0bb3d81e9a5c7f2b06")),
        bad,
    )


def test_the_credential_key_ref_is_a_secret_ref() raises:
    var base = _without(_ledger_args(), "--credential-key-ref=")
    assert_equal(
        _refused(_plus(base^, String("--credential-key-ref=caf") + _e_acute())),
        "app_framework: --credential-key-ref is not a secret reference (1 to"
        " 1024 bytes of printable ASCII)\n",
    )


def test_a_reserved_setting_name_is_refused() raises:
    var names = reserved_setting_names()
    for i in range(len(names)):
        var d = _ledger()
        d.append(_decl(names[i], SettingType.string(), False))
        assert_equal(
            _refusal(_ledger_args(), d),
            String("app_framework: setting ")
            + names[i]
            + " is reserved for the library's own flags\n",
        )


def test_a_setting_declared_twice_is_refused() raises:
    var d = _ledger()
    d.append(_decl("listen", SettingType.string(), False))
    assert_equal(
        _refusal(_ledger_args(), d),
        "app_framework: setting listen is declared twice\n",
    )


def test_a_declaration_with_a_name_changed_after_construction_is_refused() raises:
    var d = _ledger()
    d[0].name = String("Listen")
    assert_equal(
        _refusal(_ledger_args(), d),
        "app_framework: declared setting 1 has a name outside the setting"
        " grammar\n",
    )


def _decl_err(name: String, description: String) -> String:
    try:
        _ = SettingDeclaration(
            name=name,
            kind=SettingType.string(),
            required=False,
            description=description,
        )
    except e:
        return String(e)
    return String("")


def test_a_setting_name_follows_the_grammar() raises:
    var bad = (
        "app_framework: a setting name is not lowercase words joined by single"
        " underscores (1 to 64 bytes)"
    )
    assert_equal(_decl_err("a", "d"), "")
    assert_equal(_decl_err("jobs_url2", "d"), "")
    assert_equal(_decl_err(String("a") * 64, "d"), "")
    assert_equal(_decl_err(String("a") * 65, "d"), bad)
    assert_equal(_decl_err("", "d"), bad)
    assert_equal(_decl_err("2fast", "d"), bad)
    assert_equal(_decl_err("_x", "d"), bad)
    assert_equal(_decl_err("x_", "d"), bad)
    assert_equal(_decl_err("x__y", "d"), bad)
    assert_equal(_decl_err("x-y", "d"), bad)
    assert_equal(_decl_err("xY", "d"), bad)
    assert_equal(_decl_err("{a", "d"), bad)
    assert_equal(_decl_err("a{", "d"), bad)
    assert_equal(_decl_err("a:", "d"), bad)
    assert_equal(_decl_err("a/", "d"), bad)


def test_a_description_is_1_to_200_code_points_without_control() raises:
    var bad = (
        "app_framework: the description of setting x is not 1 to 200 code"
        " points without a control character"
    )
    assert_equal(_decl_err("x", _e_acute() * 200), "")
    assert_equal(_decl_err("x", String("e") * 201), bad)
    assert_equal(_decl_err("x", ""), bad)
    assert_equal(_decl_err("x", String("a") + _text(0x0A) + "b"), bad)
    assert_equal(_decl_err("x", String("a") + _text(0x7F) + "b"), bad)
    assert_equal(_decl_err("x", String("a") + _text(0xC2, 0x85) + "b"), bad)
    assert_equal(_decl_err("x", String("a") + _text(0xC2, 0xA0) + "b"), "")
    # Bytes that are not UTF-8 around 0xC2 are not read as U+0080..U+009F.
    assert_equal(_decl_err("x", String("a") + _text(0xC2)), "")
    assert_equal(_decl_err("x", String("a") + _text(0xC2, 0x41)), "")


def test_setting_types_have_their_names_and_placeholders() raises:
    assert_equal(SettingType.string().name(), "string")
    assert_equal(SettingType.integer().name(), "integer")
    assert_equal(SettingType.boolean().name(), "boolean")
    assert_equal(SettingType.duration().name(), "duration")
    assert_equal(SettingType.url().name(), "url")
    assert_equal(SettingType.secret_ref().name(), "secret_ref")
    assert_true(SettingType.url() == SettingType.url())
    assert_true(SettingType.url() != SettingType.string())


def _with(flag_value: String) -> List[String]:
    return _plus(_ledger_args(), flag_value)


def test_integer_values_at_their_boundaries() raises:
    var bad = "app_framework: --workers is not an integer in the signed 64-bit range\n"
    var top = _run(_with("--workers=9223372036854775807"))
    assert_equal(top.get_integer("workers").value(), Int64(9223372036854775807))
    var bottom = _run(_with("--workers=-9223372036854775808"))
    assert_equal(
        bottom.get_integer("workers").value(),
        -Int64(9223372036854775807) - Int64(1),
    )
    assert_equal(_run(_with("--workers=0")).get_integer("workers").value(), 0)
    assert_equal(_run(_with("--workers=-17")).get_integer("workers").value(), -17)
    assert_equal(_refused(_with("--workers=9223372036854775808")), bad)
    assert_equal(_refused(_with("--workers=-9223372036854775809")), bad)
    assert_equal(_refused(_with("--workers=99999999999999999999")), bad)
    assert_equal(_refused(_with("--workers=-0")), bad)
    assert_equal(_refused(_with("--workers=07")), bad)
    assert_equal(_refused(_with("--workers=-")), bad)
    assert_equal(_refused(_with("--workers=+1")), bad)
    assert_equal(_refused(_with("--workers=1e3")), bad)


def test_boolean_values_are_true_or_false() raises:
    assert_true(_run(_with("--verbose=true")).get_boolean("verbose").value())
    assert_false(_run(_with("--verbose=false")).get_boolean("verbose").value())
    assert_equal(
        _refused(_with("--verbose=TRUE")),
        "app_framework: --verbose is not true or false\n",
    )
    assert_equal(
        _refused(_with("--verbose=1")),
        "app_framework: --verbose is not true or false\n",
    )


def test_duration_values_at_their_boundaries() raises:
    var bad = (
        "app_framework: --export-every is not a duration (digits and one unit,"
        " s, m or h, at most 2^31 seconds)\n"
    )
    assert_equal(
        _run(_with("--export-every=0s")).get_duration("export_every").value(), 0
    )
    assert_equal(
        _run(_with("--export-every=90s")).get_duration("export_every").value(),
        90,
    )
    assert_equal(
        _run(_with("--export-every=30m")).get_duration("export_every").value(),
        1800,
    )
    assert_equal(
        _run(_with("--export-every=1h")).get_duration("export_every").value(),
        3600,
    )
    assert_equal(
        _run(_with("--export-every=2147483648s"))
        .get_duration("export_every")
        .value(),
        2147483648,
    )
    assert_equal(_refused(_with("--export-every=2147483649s")), bad)
    assert_equal(_refused(_with("--export-every=596524h")), bad)
    assert_equal(_refused(_with("--export-every=99999999999s")), bad)
    assert_equal(_refused(_with("--export-every=1h30m")), bad)
    assert_equal(_refused(_with("--export-every=10")), bad)
    assert_equal(_refused(_with("--export-every=s")), bad)
    assert_equal(_refused(_with("--export-every=05s")), bad)
    assert_equal(_refused(_with("--export-every=5d")), bad)
    assert_equal(_refused(_with("--export-every=-5s")), bad)


def test_string_values_hold_no_control_character() raises:
    var bad = (
        "app_framework: --listen is not 1 to 4096 bytes of text without a"
        " control character\n"
    )
    var base = _without(_ledger_args(), "--listen=")
    var f = _run(_plus(base.copy(), String("--listen=") + String("x") * 4096))
    assert_equal(f.get_string("listen").value().byte_length(), 4096)
    assert_equal(
        _refused(_plus(base.copy(), String("--listen=") + String("x") * 4097)),
        bad,
    )
    assert_equal(_refused(_plus(base.copy(), String("--listen=a") + _text(0x09) + "b")), bad)
    assert_equal(_refused(_plus(base.copy(), String("--listen=a") + _text(0xC2, 0x9F) + "b")), bad)
    assert_equal(
        _run(_plus(base.copy(), String("--listen=caf") + _e_acute())).get_string("listen").value(),
        String("caf") + _e_acute(),
    )


def test_url_values_are_absolute_uris_without_a_password() raises:
    var not_abs = (
        "app_framework: --jobs-url is not an absolute URI (a scheme, :, the"
        " rest)\n"
    )
    var not_ascii = (
        "app_framework: --jobs-url is not an absolute URI of printable ASCII\n"
    )
    var password = (
        "app_framework: --jobs-url carries a password: a credential is a"
        " secret_ref\n"
    )
    assert_equal(
        _run(_with("--jobs-url=https://jobs.demo.example/v1"))
        .get_url("jobs_url")
        .value(),
        "https://jobs.demo.example/v1",
    )
    _ = _run(_with("--jobs-url=urn:isbn:0451450523"))
    _ = _run(_with("--jobs-url=s3+v4.x-y://bucket/key"))
    _ = _run(_with("--jobs-url=https://user@jobs.demo.example/a:b@c"))
    _ = _run(_with("--jobs-url=https://jobs.demo.example?q=a:b@c"))
    _ = _run(_with("--jobs-url=urn:x"))
    _ = _run(_with("--jobs-url=x:/y"))
    # The authority ends at `#`: what follows is no userinfo.
    _ = _run(_with("--jobs-url=x://h#u:p@z"))
    assert_equal(_refused(_with("--jobs-url={a:b")), not_abs)
    assert_equal(_refused(_with("--jobs-url=jobs.demo.example")), not_abs)
    assert_equal(_refused(_with("--jobs-url=:rest")), not_abs)
    assert_equal(_refused(_with("--jobs-url=https:")), not_abs)
    assert_equal(_refused(_with("--jobs-url=1http://x.example")), not_abs)
    assert_equal(_refused(_with("--jobs-url=ht_tp://x")), not_abs)
    assert_equal(_refused(_with("--jobs-url=https://a.example b")), not_ascii)
    assert_equal(
        _refused(_with(String("--jobs-url=x:") + String("y") * 4095)), not_ascii
    )
    _ = _run(_with(String("--jobs-url=x:") + String("y") * 4094))
    assert_equal(
        _refused(_with("--jobs-url=https://u:p@jobs.demo.example/")), password
    )
    assert_equal(
        _refused(_with("--jobs-url=https://u:p@h.example")), password
    )


def test_secret_ref_values_are_printable_ascii_up_to_1024_bytes() raises:
    var base = _without(_ledger_args(), "--database-password-ref=")
    var bad = (
        "app_framework: --database-password-ref is not a secret reference (1"
        " to 1024 bytes of printable ASCII)\n"
    )
    _ = _run(
        _plus(base.copy(), String("--database-password-ref=") + String("r") * 1024)
    )
    _ = _run(_plus(base.copy(), "--database-password-ref=store:a b"))
    assert_equal(
        _refused(
            _plus(
                base.copy(), String("--database-password-ref=") + String("r") * 1025
            )
        ),
        bad,
    )
    assert_equal(
        _refused(_plus(base.copy(), String("--database-password-ref=a") + _text(0x7F))), bad
    )


def test_a_getter_checks_the_name_and_the_type() raises:
    var f = _run(_ledger_args())
    var undeclared = String("")
    try:
        _ = f.get_string("colour")
    except e:
        undeclared = String(e)
    assert_equal(undeclared, "app_framework: no setting colour is declared")
    var wrong = String("")
    try:
        _ = f.get_integer("listen")
    except e:
        wrong = String(e)
    assert_equal(
        wrong,
        "app_framework: setting listen is declared as string, not as integer",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
