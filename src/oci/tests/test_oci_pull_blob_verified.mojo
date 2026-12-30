# =============================================================================
# test_oci_pull_blob_verified.mojo — a pulled blob is checked as it arrives
#   and is at its path only when it is the blob its digest names.
# =============================================================================
#
#   (1) a blob that arrives in many pieces is written whole, and no partial
#       file is left;
#   (2) a blob whose bytes do not hash to its digest is refused, and nothing
#       is at its path or its partial path;
#   (3) a piece that would take a blob past its declared size is refused
#       before it is written; a blob that ends short is refused;
#   (4) a blob the registry does not serve is refused by its status;
#   (5) a file already at the path is never replaced, whether it was there
#       before the pull or appeared during it;
#   (6) a malformed descriptor is refused before any request; a receiver that
#       finished takes nothing more;
#   (7) a redirected blob is verified the same way, and the token goes to the
#       registry's host only; a redirect the client will not follow keeps
#       nothing.
# =============================================================================

from std.os.path import isfile
from std.pathlib import Path
from std.tempfile import mkdtemp
from std.testing import assert_equal, assert_false, assert_raises, assert_true

from http_core.codec.types import HTTP_METHOD_GET

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime

from oci.oci_auth import OciAuth
from oci.oci_blob_receiver import BLOB_PARTIAL_SUFFIX, OciBlobReceiver
from oci.oci_digest import digest_of_bytes
from oci.oci_fake_registry import FakeOciRegistry
from oci.oci_pull import OciPuller
from oci.oci_pull_manifest import MEDIA_TYPE_OCI_LAYER_TAR_GZIP, OciBlobDescriptor
from oci.oci_transport import OciResponse, ScriptedOciTransport

# The runtime the test passes to every registry call: the program's own.
comptime _RT = BlockingRuntime[NoopSink]

comptime _HOST: String = "registry.example.com"
comptime _REPO: String = "team/app"


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    var src = s.as_bytes()
    for i in range(len(src)):
        out.append(src[i])
    return out^


def _layer(data: List[UInt8]) -> OciBlobDescriptor:
    return OciBlobDescriptor(
        String(MEDIA_TYPE_OCI_LAYER_TAR_GZIP), digest_of_bytes(Span(data)), len(data)
    )


def _puller(var reg: FakeOciRegistry) raises -> OciPuller[FakeOciRegistry]:
    return OciPuller[FakeOciRegistry](reg^, String(_HOST), String(_REPO), OciAuth.none())


def _nothing_kept(path: String, why: String) raises:
    assert_false(isfile(path), why + String(": nothing is at the path"))
    assert_false(
        isfile(path + BLOB_PARTIAL_SUFFIX), why + String(": no partial file is left")
    )


def test_a_blob_arrives_in_pieces_and_is_kept_whole() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var data = _bytes(String("0123456789abcdefghij"))
    var reg = FakeOciRegistry(_HOST)
    reg.piece_bytes = 3
    _ = reg.seed_blob(_REPO, data)
    var puller = _puller(reg^)
    var path = mkdtemp() + String("/layer")
    puller.fetch_blob[_RT](_layer(data), path, rt.reactor())
    assert_true(Path(path).read_bytes() == data, "the file holds the blob")
    assert_false(isfile(path + BLOB_PARTIAL_SUFFIX), "the partial name is gone")
    assert_equal(puller.transport().count_calls(HTTP_METHOD_GET, String("/blobs/")), 1)
    print("  test_a_blob_arrives_in_pieces_and_is_kept_whole: PASS")


def test_a_blob_with_a_wrong_digest_is_refused_before_it_is_kept() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var built = _bytes(String("layer-as-built"))
    var served = _bytes(String("layer-swapped!"))
    var reg = FakeOciRegistry(_HOST)
    reg.piece_bytes = 4
    reg.seed_blob_as(_REPO, digest_of_bytes(Span(built)), served)
    var puller = _puller(reg^)
    var path = mkdtemp() + String("/layer")
    with assert_raises(
        contains=String("was served as bytes that hash to ") + digest_of_bytes(Span(served))
    ):
        puller.fetch_blob[_RT](_layer(built), path, rt.reactor())
    _nothing_kept(path, String("a substituted blob"))
    print("  test_a_blob_with_a_wrong_digest_is_refused_before_it_is_kept: PASS")


def test_a_piece_past_the_declared_size_is_refused_unwritten() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var declared = _bytes(String("abcd"))
    var path = mkdtemp() + String("/layer")
    var receiver = OciBlobReceiver(_layer(declared), path.copy())
    var first = _bytes(String("abc"))
    receiver.accept(Span(first))
    var second = _bytes(String("def"))
    with assert_raises(contains="is longer than the 4 bytes its descriptor declares"):
        receiver.accept(Span(second))
    assert_equal(receiver.received_bytes(), 3, "the refused piece was not taken")
    receiver.abandon()
    _nothing_kept(path, String("an abandoned receiver"))

    # The same through the registry: the blob is served longer than declared.
    var reg = FakeOciRegistry(_HOST)
    reg.piece_bytes = 3
    reg.seed_blob_as(_REPO, digest_of_bytes(Span(declared)), _bytes(String("abcdefgh")))
    var puller = _puller(reg^)
    var path2 = mkdtemp() + String("/layer")
    with assert_raises(contains="is longer than the 4 bytes"):
        puller.fetch_blob[_RT](_layer(declared), path2, rt.reactor())
    _nothing_kept(path2, String("a blob longer than declared"))
    print("  test_a_piece_past_the_declared_size_is_refused_unwritten: PASS")


def test_a_blob_that_ends_short_is_refused() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var declared = _bytes(String("abcdefgh"))
    var reg = FakeOciRegistry(_HOST)
    reg.seed_blob_as(_REPO, digest_of_bytes(Span(declared)), _bytes(String("abcd")))
    var puller = _puller(reg^)
    var path = mkdtemp() + String("/layer")
    with assert_raises(contains="ended after 4 of the 8 bytes"):
        puller.fetch_blob[_RT](_layer(declared), path, rt.reactor())
    _nothing_kept(path, String("a short blob"))
    print("  test_a_blob_that_ends_short_is_refused: PASS")


def test_a_blob_the_registry_does_not_serve_is_refused() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var puller = _puller(FakeOciRegistry(_HOST))
    var path = mkdtemp() + String("/layer")
    with assert_raises(contains="answered 404"):
        puller.fetch_blob[_RT](_layer(_bytes(String("absent"))), path, rt.reactor())
    _nothing_kept(path, String("a missing blob"))
    print("  test_a_blob_the_registry_does_not_serve_is_refused: PASS")


def test_a_file_at_the_path_is_never_replaced() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var data = _bytes(String("the layer"))
    var reg = FakeOciRegistry(_HOST)
    _ = reg.seed_blob(_REPO, data)
    var puller = _puller(reg^)
    var path = mkdtemp() + String("/layer")
    Path(path).write_text(String("keep me"))
    with assert_raises(contains="a file is already at"):
        puller.fetch_blob[_RT](_layer(data), path, rt.reactor())
    assert_equal(Path(path).read_text(), String("keep me"), "the file is as it was")
    assert_equal(puller.transport().call_count(), 0, "refused before any request")

    # A file that appears at the path while the blob arrives wins as well.
    var raced = mkdtemp() + String("/layer")
    var receiver = OciBlobReceiver(_layer(data), raced.copy())
    receiver.accept(Span(data))
    Path(raced).write_text(String("racer"))
    with assert_raises(contains="a file is already at"):
        receiver.finish()
    assert_equal(Path(raced).read_text(), String("racer"), "the racer's file stays")
    assert_false(isfile(raced + BLOB_PARTIAL_SUFFIX), "no partial file is left")
    print("  test_a_file_at_the_path_is_never_replaced: PASS")


def test_a_malformed_descriptor_is_refused_and_a_finished_receiver_is_closed() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var puller = _puller(FakeOciRegistry(_HOST))
    var dir = mkdtemp()
    with assert_raises(contains="malformed digest"):
        puller.fetch_blob[_RT](
            OciBlobDescriptor(String(MEDIA_TYPE_OCI_LAYER_TAR_GZIP), String("sha256:ABC"), 1),
            dir + String("/a"),
            rt.reactor(),
        )
    var data = _bytes(String("x"))
    with assert_raises(contains="has a negative size"):
        puller.fetch_blob[_RT](
            OciBlobDescriptor(
                String(MEDIA_TYPE_OCI_LAYER_TAR_GZIP), digest_of_bytes(Span(data)), -1
            ),
            dir + String("/b"),
            rt.reactor(),
        )
    assert_equal(puller.transport().call_count(), 0, "refused before any request")
    _nothing_kept(dir + String("/a"), String("a malformed digest"))
    _nothing_kept(dir + String("/b"), String("a negative size"))

    var path = dir + String("/c")
    var receiver = OciBlobReceiver(_layer(data), path.copy())
    receiver.accept(Span(data))
    receiver.finish()
    with assert_raises(contains="is closed"):
        receiver.accept(Span(data))
    assert_true(Path(path).read_bytes() == data, "the finished blob stays whole")
    print("  test_a_malformed_descriptor_is_refused_and_a_finished_receiver_is_closed: PASS")


def test_a_redirected_blob_is_verified_and_the_token_stays_home() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var data = _bytes(String("layer bytes behind a redirect"))
    var t = ScriptedOciTransport()
    var challenge = OciResponse(401)
    challenge.with_header(
        String("www-authenticate"),
        String(
            'Bearer realm="https://registry.example.com/token?x=1#ignored",'
            'service="registry.example.com"'
        ),
    )
    t.queue(challenge^)
    var token = OciResponse(200)
    token.with_body(_bytes(String('{"access_token":"tok-1"}')))
    t.queue(token^)
    var moved = OciResponse(307)
    moved.with_header(String("location"), String("https://cdn.example.net/blob/abc"))
    t.queue(moved^)
    var blob = OciResponse(200)
    blob.with_body(data.copy())
    t.queue(blob^)

    var puller = OciPuller[ScriptedOciTransport](
        t^, String(_HOST), String(_REPO), OciAuth.none()
    )
    var path = mkdtemp() + String("/layer")
    puller.fetch_blob[_RT](_layer(data), path, rt.reactor())
    assert_true(Path(path).read_bytes() == data, "the redirected blob is kept whole")
    ref seen = puller.transport()
    assert_equal(seen.call_count(), 4)
    assert_equal(seen.call_auth(0), String(""), "no token before the challenge")
    assert_equal(
        seen.call_path(1),
        String("/token?x=1&service=registry.example.com&scope=repository:team/app:pull"),
        "the realm's query is kept, its fragment dropped, the service and the pull scope added",
    )
    assert_equal(seen.call_auth(2), String("Bearer tok-1"), "the blob GET carries the token")
    assert_equal(seen.call_registry(3), String("cdn.example.net"))
    assert_equal(seen.call_auth(3), String(""), "the token does not follow to another host")
    print("  test_a_redirected_blob_is_verified_and_the_token_stays_home: PASS")


def test_a_redirect_the_client_will_not_follow_keeps_nothing() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var data = _bytes(String("never fetched"))
    var t = ScriptedOciTransport()
    var plain = OciResponse(307)
    plain.with_header(String("location"), String("http://cdn.example.net/blob"))
    t.queue(plain^)
    var puller = OciPuller[ScriptedOciTransport](
        t^, String(_HOST), String(_REPO), OciAuth.none()
    )
    var path = mkdtemp() + String("/layer")
    with assert_raises(contains="PLAINTEXT"):
        puller.fetch_blob[_RT](_layer(data), path, rt.reactor())
    _nothing_kept(path, String("a plaintext redirect"))

    var loop = ScriptedOciTransport()
    for _ in range(6):
        var again = OciResponse(307)
        again.with_header(String("location"), String("/v2/team/app/blobs/elsewhere"))
        loop.queue(again^)
    var looping = OciPuller[ScriptedOciTransport](
        loop^, String(_HOST), String(_REPO), OciAuth.none()
    )
    var path2 = mkdtemp() + String("/layer")
    with assert_raises(contains="was redirected more than 5 times"):
        looping.fetch_blob[_RT](_layer(data), path2, rt.reactor())
    _nothing_kept(path2, String("a redirect loop"))
    print("  test_a_redirect_the_client_will_not_follow_keeps_nothing: PASS")


def main() raises:
    test_a_blob_arrives_in_pieces_and_is_kept_whole()
    test_a_blob_with_a_wrong_digest_is_refused_before_it_is_kept()
    test_a_piece_past_the_declared_size_is_refused_unwritten()
    test_a_blob_that_ends_short_is_refused()
    test_a_blob_the_registry_does_not_serve_is_refused()
    test_a_file_at_the_path_is_never_replaced()
    test_a_malformed_descriptor_is_refused_and_a_finished_receiver_is_closed()
    test_a_redirected_blob_is_verified_and_the_token_stays_home()
    test_a_redirect_the_client_will_not_follow_keeps_nothing()
    print("test_oci_pull_blob_verified: ALL PASS")
