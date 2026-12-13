# =============================================================================
# toml/tests/test_write_golden.mojo — the two files a Mac's first install
# writes, byte for byte.
# =============================================================================
#
# hostkeeper-bootstrap writes `hostkeeper.toml` (the daemon's configuration:
# three strings and the table `trusted_signers` of two strings, an array of
# strings and a boolean) and `macos-pkg.toml` (one array of strings), each as
# a comment line followed by `Display` of a `toml::Table` (Rust's `toml`
# crate 1.1.8, keys in byte order). The goldens in tests/golden/ are those
# texts for the fixture tables below, whose keys are set in the order the
# Rust code inserts them, not the order they are written in.
#
# Holds that the comment line plus `write_toml` of each fixture equals its
# golden byte for byte, and that each golden reads back to a table equal to
# its fixture. The comment line is the one hostkeeper-bootstrap writes, word
# for word; the design page it names is in the hostkeeper repository.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from toml import TomlKind, TomlValue, parse_toml, write_toml


comptime _DIR = "src/toml/tests/golden/"
comptime _HEADER = (
    "# Written by hostkeeper-bootstrap (docs/design/mac-bootstrap.md).\n"
)
comptime _CA = "3d2a0000000000000000000000000000000000000000000000000000000000aa"


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _daemon_config() raises -> TomlValue:
    """The daemon configuration of a fixture Mac, set in the Rust order."""
    var top = TomlValue(TomlKind.TABLE)
    top.set("coordinator", TomlValue(string="https://coordinator.example"))
    top.set("ca_sha256", TomlValue(string=_CA))
    top.set("release_channel", TomlValue(string="https://packages.example"))
    var trusted = TomlValue(TomlKind.TABLE)
    trusted.set("organisation", TomlValue(string="komira-ai"))
    trusted.set("workflow", TomlValue(string=".github/workflows/release.yml"))
    var refs = List[String]()
    refs.append("refs/tags/*")
    refs.append("refs/heads/main")
    trusted.set("refs", TomlValue(strings=refs))
    trusted.set("hosted_runner", TomlValue(boolean=True))
    top.set("trusted_signers", trusted^)
    return top^


def _signers_file() raises -> TomlValue:
    var signers = List[String]()
    var named = String()
    for _ in range(32):
        named += "ab"
    signers.append(named)
    signers.append(_CA)
    var top = TomlValue(TomlKind.TABLE)
    top.set("signers", TomlValue(strings=signers))
    return top^


def _assert_same(got: TomlValue, want: TomlValue, place: String) raises:
    """`got` and `want` hold the same keys, kinds and values; a table's key
    order is not compared (the writer writes keys in byte order)."""
    assert_true(got.kind() == want.kind(), String(place, ": kind"))
    var kind = want.kind()
    if kind == TomlKind.TABLE:
        var keys = want.keys()
        assert_equal(len(got), len(keys), String(place, ": key count"))
        for i in range(len(keys)):
            assert_true(got.has(keys[i]), String(place, ": ", keys[i]))
            _assert_same(
                got.get(keys[i]), want.get(keys[i]), String(place, ".", keys[i])
            )
    elif kind == TomlKind.ARRAY:
        assert_equal(len(got), len(want), String(place, ": length"))
        for i in range(len(want)):
            _assert_same(got.at(i), want.at(i), String(place, "[", i, "]"))
    elif kind == TomlKind.STRING:
        assert_equal(got.as_string(), want.as_string(), place)
    elif kind == TomlKind.INTEGER:
        assert_equal(got.as_int(), want.as_int(), place)
    else:
        assert_equal(got.as_bool(), want.as_bool(), place)


def test_the_daemon_config_equals_the_bootstrap_golden() raises:
    var golden = _read(String(_DIR, "hostkeeper.toml"))
    assert_equal(String(_HEADER, write_toml(_daemon_config())), golden)


def test_the_signers_file_equals_the_bootstrap_golden() raises:
    var golden = _read(String(_DIR, "macos-pkg.toml"))
    assert_equal(String(_HEADER, write_toml(_signers_file())), golden)


def test_each_golden_reads_back_equal_to_its_fixture() raises:
    var daemon = _read(String(_DIR, "hostkeeper.toml"))
    _assert_same(parse_toml(daemon.as_bytes()), _daemon_config(), "daemon")
    var signers = _read(String(_DIR, "macos-pkg.toml"))
    _assert_same(parse_toml(signers.as_bytes()), _signers_file(), "signers")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
