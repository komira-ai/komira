# =============================================================================
# test_oci_pull_bearer.mojo — a pull answers a registry's Bearer challenge.
# =============================================================================
#
#   (1) a 401 with a Bearer challenge is answered once: the realm is asked
#       for a token with the challenge's service and scope, the request is
#       sent again with the token, and the token serves the config and blob
#       GETs that follow without a second sign-in;
#   (2) the caller's credentials go to the realm only when it is on the
#       registry's own host; a realm elsewhere is asked anonymously;
#   (3) a challenge without a scope asks for the repository's pull scope,
#       one without a service sends none;
#   (4) a second 401 (the registry refuses its own token), a 401 without a
#       challenge, a challenge that is not Bearer, a realm that is not an
#       https URL or has no path, and a realm that refuses are each refused
#       by name;
#   (5) the challenge text, the query escaping and the token answer are read
#       as registries write them.
# =============================================================================

from std.tempfile import mkdtemp
from std.testing import assert_equal, assert_raises, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime

from http_core.codec.types import HTTP_METHOD_GET

from oci.oci_auth import OciAuth
from oci.oci_bearer import (
    MAX_TOKEN_ANSWER_BYTES,
    parse_bearer_challenge,
    query_escape,
    token_from_answer,
)
from oci.oci_digest import digest_of_bytes
from oci.oci_fake_registry import FakeOciRegistry
from oci.oci_pull import OciPuller
from oci.oci_pull_manifest import (
    MEDIA_TYPE_OCI_CONFIG,
    MEDIA_TYPE_OCI_LAYER_TAR_GZIP,
    OciPlatform,
    OciPullKind,
)
from oci.oci_ref import MEDIA_TYPE_OCI_MANIFEST
from oci.oci_transport import OciRequest, OciResponse, ScriptedOciTransport

# The runtime the test passes to every registry call: the program's own.
comptime _RT = BlockingRuntime[NoopSink]

comptime _HOST: String = "registry.example.com"
comptime _REPO: String = "team/app"
comptime _TOKEN: String = "pull-token-1"


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    var src = s.as_bytes()
    for i in range(len(src)):
        out.append(src[i])
    return out^


def _desc(media: String, digest: String, size: Int) -> String:
    return (
        String('{"mediaType":"') + media + String('","digest":"') + digest
        + String('","size":') + String(size) + String("}")
    )


def _kind() -> OciPullKind:
    return OciPullKind(OciPlatform(String("linux"), String("amd64")), False)


def _signed_in_registry(realm: String) -> FakeOciRegistry:
    """A registry that takes only `Bearer pull-token-1`, names `realm` in its
    challenge, and issues that token from `/token` on its own host."""
    var reg = FakeOciRegistry(_HOST)
    reg.required_authorization = String("Bearer ") + _TOKEN
    reg.www_authenticate = (
        String('Bearer realm="') + realm
        + String('",service="registry.example.com",scope="repository:team/app:pull"')
    )
    reg.token_path = String("/token")
    reg.token_answer = String('{"token":"') + _TOKEN + String('"}')
    return reg^


def _seed_image(mut reg: FakeOciRegistry) -> String:
    var config = _bytes(String('{"os":"linux","architecture":"amd64"}'))
    var layer = _bytes(String("the only layer"))
    var cd = reg.seed_blob(_REPO, config)
    var ld = reg.seed_blob(_REPO, layer)
    var manifest = _bytes(
        String('{"schemaVersion":2,"mediaType":"') + MEDIA_TYPE_OCI_MANIFEST
        + String('","config":') + _desc(MEDIA_TYPE_OCI_CONFIG, cd, len(config))
        + String(',"layers":[') + _desc(MEDIA_TYPE_OCI_LAYER_TAR_GZIP, ld, len(layer)) + String("]}")
    )
    return reg.seed_manifest(_REPO, MEDIA_TYPE_OCI_MANIFEST, manifest)


def _basic(user: String, password: String) -> String:
    var probe = OciRequest(HTTP_METHOD_GET, String(_HOST), String("/"))
    OciAuth.basic(user.copy(), password.copy()).apply(probe)
    return probe.header_value(String("authorization"))


def test_a_bearer_challenge_is_answered() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var reg = _signed_in_registry(String("https://registry.example.com/token"))
    var digest = _seed_image(reg)
    var puller = OciPuller[FakeOciRegistry](reg^, String(_HOST), String(_REPO), OciAuth.none())
    var m = puller.fetch_manifest[_RT](digest, _kind(), rt.reactor())
    _ = puller.fetch_config[_RT](m, _kind(), rt.reactor())
    puller.fetch_blob[_RT](m.layers[0], mkdtemp() + String("/layer"), rt.reactor())
    ref seen = puller.transport()
    assert_equal(seen.call_count(), 5, "manifest, token, manifest again, config, blob")
    assert_equal(seen.call_auth(0), String(""), "the first GET is anonymous")
    assert_equal(
        seen.call_path(1),
        String("/token?service=registry.example.com&scope=repository:team/app:pull"),
        "the realm is asked with the challenge's service and scope",
    )
    assert_equal(seen.call_auth(1), String(""), "no credentials were given")
    for i in range(2, 5):
        assert_equal(seen.call_auth(i), String("Bearer ") + _TOKEN, "the token serves every later GET")
    assert_true(seen.call_path(2).endswith(digest), "the manifest GET is sent again")
    print("  test_a_bearer_challenge_is_answered: PASS")


def test_credentials_go_only_to_the_registrys_own_realm() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var basic = _basic(String("puller"), String("secret"))
    var reg = _signed_in_registry(String("https://registry.example.com/token"))
    reg.token_required_authorization = basic.copy()
    var digest = _seed_image(reg)
    var puller = OciPuller[FakeOciRegistry](
        reg^, String(_HOST), String(_REPO), OciAuth.basic(String("puller"), String("secret"))
    )
    _ = puller.fetch_manifest[_RT](digest, _kind(), rt.reactor())
    assert_equal(puller.transport().call_auth(1), basic, "the own realm gets the credentials")
    assert_equal(puller.transport().call_auth(2), String("Bearer ") + _TOKEN, "the manifest gets only the token")

    var away = _signed_in_registry(String("https://auth.example.net/token"))
    var d2 = _seed_image(away)
    var elsewhere = OciPuller[FakeOciRegistry](
        away^, String(_HOST), String(_REPO), OciAuth.basic(String("puller"), String("secret"))
    )
    with assert_raises(contains="the token realm on auth.example.net answered 404"):
        _ = elsewhere.fetch_manifest[_RT](d2, _kind(), rt.reactor())
    assert_equal(elsewhere.transport().call_host(1), String("auth.example.net"))
    assert_equal(elsewhere.transport().call_auth(1), String(""), "a realm elsewhere is asked anonymously")
    print("  test_credentials_go_only_to_the_registrys_own_realm: PASS")


def test_a_challenge_without_scope_or_service_asks_for_the_pull_scope() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var t = ScriptedOciTransport()
    var challenge = OciResponse(401)
    challenge.with_header(String("www-authenticate"), String("Bearer realm=https://registry.example.com/token"))
    t.queue(challenge^)
    var token = OciResponse(200)
    token.with_body(_bytes(String('{"token":"t"}')))
    t.queue(token^)
    t.queue(OciResponse(404))
    var puller = OciPuller[ScriptedOciTransport](t^, String(_HOST), String(_REPO), OciAuth.none())
    with assert_raises(contains="answered 404"):
        _ = puller.fetch_manifest[_RT](digest_of_bytes(Span(_bytes(String("m")))), _kind(), rt.reactor())
    assert_equal(
        puller.transport().call_path(1), String("/token?scope=repository:team/app:pull")
    )
    assert_equal(puller.transport().call_auth(2), String("Bearer t"))
    print("  test_a_challenge_without_scope_or_service_asks_for_the_pull_scope: PASS")


def test_a_401_from_another_host_is_not_a_challenge() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var t = ScriptedOciTransport()
    var moved = OciResponse(307)
    moved.with_header(String("location"), String("https://cdn.example.net/blob"))
    t.queue(moved^)
    var foreign = OciResponse(401)
    foreign.with_header(
        String("www-authenticate"), String('Bearer realm="https://cdn.example.net/token"')
    )
    t.queue(foreign^)
    var puller = OciPuller[ScriptedOciTransport](t^, String(_HOST), String(_REPO), OciAuth.none())
    with assert_raises(contains="(last answered by cdn.example.net) answered 401"):
        _ = puller.fetch_manifest[_RT](digest_of_bytes(Span(_bytes(String("m")))), _kind(), rt.reactor())
    assert_equal(puller.transport().call_count(), 2, "no token is asked of the other host")
    print("  test_a_401_from_another_host_is_not_a_challenge: PASS")


def _refused_with(var reg: FakeOciRegistry, needle: String) raises -> Int:
    """Pull an image `reg` holds; it must be refused naming `needle`. The
    number of calls sent."""
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var digest = _seed_image(reg)
    var puller = OciPuller[FakeOciRegistry](reg^, String(_HOST), String(_REPO), OciAuth.none())
    var said = String("")
    try:
        _ = puller.fetch_manifest[_RT](digest, _kind(), rt.reactor())
    except e:
        said = String(e)
    assert_true(
        said.find(needle).or_else(-1) >= 0,
        String("must be refused naming '") + needle + String("', got: '") + said + String("'"),
    )
    return puller.transport().call_count()


def test_a_challenge_the_pull_cannot_answer_is_refused() raises:
    var refuses_own = _signed_in_registry(String("https://registry.example.com/token"))
    refuses_own.token_answer = String('{"token":"another-token"}')
    assert_equal(
        _refused_with(refuses_own^, String("the registry refused the token it issued")),
        3,
        "one sign-in, never a second",
    )
    var silent = _signed_in_registry(String("https://registry.example.com/token"))
    silent.www_authenticate = String("")
    _ = _refused_with(silent^, String("answered 401 with no WWW-Authenticate"))
    var basic_only = _signed_in_registry(String("https://registry.example.com/token"))
    basic_only.www_authenticate = String('Basic realm="registry"')
    _ = _refused_with(basic_only^, String("asks for 'Basic' authentication"))
    var plain = _signed_in_registry(String("http://registry.example.com/token"))
    assert_equal(
        _refused_with(plain^, String("the token realm 'http://registry.example.com/token' is not an https URL")),
        1,
        "nothing is sent to a plaintext realm",
    )
    var rootless = _signed_in_registry(String("https://registry.example.com"))
    _ = _refused_with(rootless^, String("has no host or no path"))
    var locked = _signed_in_registry(String("https://registry.example.com/token"))
    locked.token_required_authorization = String("Basic c29tZW9uZTplbHNl")
    _ = _refused_with(locked^, String("the token realm on registry.example.com answered 401"))
    print("  test_a_challenge_the_pull_cannot_answer_is_refused: PASS")


def test_a_challenge_is_read_as_registries_write_it() raises:
    var hub = parse_bearer_challenge(
        String(
            'Bearer realm="https://auth.example/token",service="registry.example",'
            'scope="repository:library/x:pull,push"'
        )
    )
    assert_equal(hub.realm, String("https://auth.example/token"))
    assert_equal(hub.service.value(), String("registry.example"))
    assert_equal(hub.scope.value(), String("repository:library/x:pull,push"), "a comma inside quotes")
    var loose = parse_bearer_challenge(String("bearer Realm=https://auth.example/t, service=s"))
    assert_equal(loose.realm, String("https://auth.example/t"), "any case, unquoted")
    assert_equal(loose.service.value(), String("s"))
    assert_true(not loose.scope, "no scope named")
    var extra = parse_bearer_challenge(String('Bearer realm="r",error="invalid_token"'))
    assert_equal(extra.realm, String("r"), "an unknown parameter is skipped")
    var open_quote = parse_bearer_challenge(String('Bearer realm="https://auth.example/t'))
    assert_equal(open_quote.realm, String("https://auth.example/t"), "an unclosed quote runs to the end")
    with assert_raises(contains="'Basic'"):
        _ = parse_bearer_challenge(String('Basic realm="x"'))
    with assert_raises(contains="names no realm"):
        _ = parse_bearer_challenge(String('Bearer service="x"'))
    with assert_raises(contains="names no realm"):
        _ = parse_bearer_challenge(String("Bearer"))
    with assert_raises(contains="names no realm"):
        _ = parse_bearer_challenge(String("Bearer realm"))
    print("  test_a_challenge_is_read_as_registries_write_it: PASS")


def test_query_values_are_escaped() raises:
    assert_equal(
        query_escape(String("repository:library/busybox:pull")),
        String("repository:library/busybox:pull"),
    )
    assert_equal(query_escape(String("a b&c=d,é~_.-")), String("a%20b%26c%3Dd%2C%C3%A9~_.-"))
    assert_equal(query_escape(String("AZaz09")), String("AZaz09"))
    print("  test_query_values_are_escaped: PASS")


def test_a_token_answer_is_read() raises:
    assert_equal(token_from_answer(_bytes(String('{"token":"a"}'))), String("a"))
    assert_equal(token_from_answer(_bytes(String('{"access_token":"b"}'))), String("b"))
    assert_equal(
        token_from_answer(_bytes(String('{"token":"","access_token":"c"}'))),
        String("c"),
        "an empty token falls back to access_token",
    )
    with assert_raises(contains="holds no token"):
        _ = token_from_answer(_bytes(String('{"token":5}')))
    with assert_raises(contains="is not a JSON object"):
        _ = token_from_answer(_bytes(String("[]")))
    with assert_raises(contains="is not JSON"):
        _ = token_from_answer(_bytes(String("token=a")))
    var big = List[UInt8](length=MAX_TOKEN_ANSWER_BYTES + 1, fill=UInt8(32))
    with assert_raises(contains="above the limit of 65536 bytes"):
        _ = token_from_answer(big)
    print("  test_a_token_answer_is_read: PASS")


def main() raises:
    test_a_bearer_challenge_is_answered()
    test_credentials_go_only_to_the_registrys_own_realm()
    test_a_challenge_without_scope_or_service_asks_for_the_pull_scope()
    test_a_401_from_another_host_is_not_a_challenge()
    test_a_challenge_the_pull_cannot_answer_is_refused()
    test_a_challenge_is_read_as_registries_write_it()
    test_query_values_are_escaped()
    test_a_token_answer_is_read()
    print("test_oci_pull_bearer: ALL PASS")
