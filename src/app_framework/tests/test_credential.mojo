# =============================================================================
# test_credential.mojo: the app credential's key, read through
#   --credential-key-ref, and the credential it signs.
# =============================================================================
#
# What each case holds:
# - the key is the base64url secret the reference names, decoded to the
#   32-byte scalar: a credential signed with it verifies against that
#   scalar's public key, with `iss`, `sub` and `aud` the app id, `sub_kind`
#   service, `org` the nil UUID and a 300-second life;
# - a missing reference, a reference the store cannot resolve, a secret
#   that is not base64url, and one of 31 or 33 bytes are each refused by
#   the exact line, which names the flag and holds neither the secret nor
#   the store's own message;
# - a credential needs --app-id, and a scalar outside 1..n-1 is refused by
#   jose.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from app_framework import (
    CREDENTIAL_ORG,
    AppFlags,
    SettingDeclaration,
    credential_key,
    credential_source,
)
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from identity_token import IdentityTokenVerifier, SubjectKind, identity_signer
from jwks import Jwk, parse_jwk_set, render_jwk_set
from secret_store import SecretStore, SecretValue, StaticSecretStore
from uuid.uuid import from_hyphenated

comptime APP = "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"
comptime KEY_REF = "store:ledger/credential-key"
# The 32-byte scalar 31 zero bytes then 0x41, in base64url without padding.
comptime KEY_B64 = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEE"
comptime NOW: Int64 = 1800000000
comptime _Blocking = BlockingRuntime[NoopSink]


def _blocking_credential_key[
    S: SecretStore
](flags: AppFlags, mut store: S) raises -> SecretValue:
    """`credential_key` as a synchronous program calls it: on the reactor of
    the `BlockingRuntime` it built."""
    var rt = _Blocking.new(NoopSink(_placeholder=UInt8(0)))
    return credential_key[S, _Blocking](flags, store, rt.reactor())


def _scalar(last: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(last)
    return d^


def _flags(with_app: Bool, with_ref: Bool) raises -> AppFlags:
    var a = List[String]()
    a.append(String("--issuer-url=https://login.demo.example"))
    a.append(String("--registry-url=https://login.demo.example"))
    a.append(String("--notifications-url=https://notify.demo.example"))
    a.append(String("--relay-url=https://relay.demo.example"))
    if with_app:
        a.append(String("--app-id=") + APP)
    if with_ref:
        a.append(String("--credential-key-ref=") + KEY_REF)
    var start = AppFlags.parse(a, List[SettingDeclaration](), version=String("1"))
    return start.take_flags()


def _store(value: String) -> StaticSecretStore:
    var s = StaticSecretStore()
    s.put(String(KEY_REF), value)
    return s^


def _key_err(flags: AppFlags, value: String) -> String:
    var store = _store(value)
    try:
        _ = _blocking_credential_key(flags, store)
    except e:
        return String(e)
    return String("")


def _verifier() raises -> IdentityTokenVerifier:
    var keys = List[Jwk]()
    keys.append(identity_signer(SecretValue(Span(_scalar(0x41)))).public_jwk())
    return IdentityTokenVerifier(
        parse_jwk_set(render_jwk_set(keys)),
        issuer=String(APP),
        audience=from_hyphenated(APP),
    )


def test_the_key_signs_a_credential_naming_the_app() raises:
    var flags = _flags(True, True)
    var store = _store(KEY_B64)
    var key = _blocking_credential_key(flags, store)
    assert_equal(key.len(), 32)
    assert_equal(store.resolve_count(), 1)
    var source = credential_source(flags, key^)
    var token = source.token_at(NOW)
    var claim = _verifier().verify(token, NOW)
    assert_equal(claim.issuer(), APP)
    assert_equal(claim.subject().to_hyphenated(), APP)
    assert_equal(claim.audience().to_hyphenated(), APP)
    assert_true(claim.subject_kind() == SubjectKind.service())
    assert_equal(claim.org().to_hyphenated(), CREDENTIAL_ORG)
    assert_equal(claim.exp() - claim.iat(), Int64(300))


def test_a_missing_reference_is_refused() raises:
    assert_equal(
        _key_err(_flags(True, False), KEY_B64),
        "app_framework: --credential-key-ref is missing",
    )


def test_an_unresolved_reference_names_the_flag_only() raises:
    var store = StaticSecretStore()
    var err = String("")
    try:
        _ = _blocking_credential_key(_flags(True, True), store)
    except e:
        err = String(e)
    assert_equal(
        err, "app_framework: the secret store could not resolve --credential-key-ref"
    )


def test_a_secret_that_is_not_a_32_byte_key_is_refused_without_echo() raises:
    var bad = (
        "app_framework: the secret --credential-key-ref names is not a 32-byte"
        " P-256 private key in base64url"
    )
    var flags = _flags(True, True)
    assert_equal(_key_err(flags, "not base64url!"), bad)
    # 31 bytes and 33 bytes.
    assert_equal(_key_err(flags, "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAQQ"), bad)
    assert_equal(
        _key_err(flags, "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABB"), bad
    )


def test_a_credential_needs_the_app_id() raises:
    var err = String("")
    try:
        _ = credential_source(
            _flags(False, True), SecretValue(Span(_scalar(0x41)))
        )
    except e:
        err = String(e)
    assert_equal(err, "app_framework: --app-id is missing")


def test_a_zero_scalar_is_refused_by_jose() raises:
    var err = String("")
    try:
        _ = credential_source(_flags(True, True), SecretValue(Span(_scalar(0))))
    except e:
        err = String(e)
    assert_true(err.startswith("JoseError: "), err)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
