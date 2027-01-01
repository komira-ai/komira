"""komira's credentials: the values `files` takes as its `credential=`, built
with no library.

What it holds:
- each kind (`aws_keys`, `aws_profile`, `gcp_token`, `azure_key`, `azure_sas`)
  keeps its name and writes its kind, name and non-secret settings (an AWS
  profile's name among them), with each secret as
  `<set>` and never the value; `ambient()` and `anonymous()` write their name;
- a name that is empty, over 128 bytes, holds a character outside ASCII
  letters, digits, `_`, `.` and `-`, or is `ambient` or `anonymous` in any case
  is refused (ARGUMENT_INVALID at stage SETUP);
- a value that is empty, holds a NUL byte or is over 4096 bytes is refused
  naming its keyword, and no message holds a value or a refused name.
"""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import Credential, ambient, anonymous, aws_keys, aws_profile, azure_key, azure_sas, gcp_token
from komira_error import KomiraError, Stage


def _build(which: Int) raises KomiraError -> Credential:
    """The credential of each refused case: an empty name, a name of 129
    bytes, one with a space, one outside ASCII, `Ambient`, `ANONYMOUS`, an
    empty key id, a secret with a NUL byte, a key of 4097 bytes, an empty
    session token, an empty AWS profile and one of 4097 bytes."""
    if which == 0:
        return gcp_token("", token="t")
    if which == 1:
        return gcp_token("n" * 129, token="t")
    if which == 2:
        return gcp_token("my cred", token="t")
    if which == 3:
        return gcp_token("caf\u00e9", token="t")
    if which == 4:
        return gcp_token("Ambient", token="t")
    if which == 5:
        return gcp_token("ANONYMOUS", token="t")
    if which == 6:
        return aws_keys("lake", key_id="", secret="s")
    if which == 7:
        return aws_keys("lake", key_id="k", secret="se\0cret")
    if which == 8:
        return azure_key("a", account="acct", key="k" * 4097)
    if which == 9:
        return aws_keys("lake", key_id="k", secret="s", session_token="")
    if which == 10:
        return aws_profile("lake", profile="")
    return aws_profile("lake", profile="p" * 4097)


def _refusal(which: Int) -> KomiraError:
    try:
        _ = _build(which)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "the credential was not refused")


def _assert_refused(e: KomiraError, message: String) raises:
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "ARGUMENT_INVALID")
    assert_equal(String(e), message)
    assert_false(Bool(e.status))


def test_a_credential_writes_its_kind_and_name_and_hides_its_secrets() raises:
    assert_equal(String(aws_keys("lake", key_id="AKIDSECRET", secret="TOPSECRET")), "AwsKeys(lake, key_id=<set>, secret=<set>)")
    assert_equal(
        String(aws_keys("lake", key_id="AKIDSECRET", secret="TOPSECRET", session_token="TOKENSECRET")),
        "AwsKeys(lake, key_id=<set>, secret=<set>, session_token=<set>)",
    )
    assert_equal(String(aws_profile("lake", profile="analytics")), "AwsProfile(lake, profile=analytics)")
    assert_equal(aws_profile("lake", profile="analytics").name(), "lake")
    assert_equal(String(gcp_token("g", token="TOKENSECRET")), "GcpToken(g, token=<set>)")
    assert_equal(String(azure_key("a", account="acct", key="KEYSECRET")), "AzureKey(a, account=acct, key=<set>)")
    assert_equal(String(azure_sas("a", account="acct", sas="SASSECRET")), "AzureSas(a, account=acct, sas=<set>)")
    assert_equal(String(ambient()), "ambient")
    assert_equal(String(anonymous()), "anonymous")
    assert_equal(aws_keys("lake", key_id="k", secret="s").name(), "lake")
    assert_equal(ambient().name(), "ambient")
    assert_equal(anonymous().name(), "anonymous")


def test_a_name_outside_the_grammar_or_reserved_is_refused() raises:
    var grammar = "a credential name must be 1 to 128 ASCII letters, digits, '_', '.' or '-'"
    for which in range(4):
        _assert_refused(_refusal(which), grammar)
    var reserved = "the credential names ambient and anonymous are reserved: use ambient() or anonymous()"
    _assert_refused(_refusal(4), reserved)
    _assert_refused(_refusal(5), reserved)
    assert_equal(gcp_token("n" * 128, token="t").name(), "n" * 128)
    assert_equal(gcp_token("a_b.c-9", token="t").name(), "a_b.c-9")


def test_a_value_that_is_empty_has_a_nul_or_is_too_long_is_refused_without_quoting_it() raises:
    _assert_refused(_refusal(6), "key_id= is empty")
    _assert_refused(_refusal(7), "secret= holds a NUL byte")
    _assert_refused(_refusal(8), "key= is longer than 4096 bytes of UTF-8")
    _assert_refused(_refusal(9), "session_token= is empty")
    _assert_refused(_refusal(10), "profile= is empty")
    _assert_refused(_refusal(11), "profile= is longer than 4096 bytes of UTF-8")
    assert_equal(aws_profile("lake", profile="p" * 4096).name(), "lake")
    assert_equal(String(azure_key("a", account="acct", key="k" * 4096)), "AzureKey(a, account=acct, key=<set>)")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
