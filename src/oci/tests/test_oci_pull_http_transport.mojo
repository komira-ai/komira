# =============================================================================
# test_oci_pull_http_transport.mojo — `HttpOciTransport.fetch_into` reads a
#   blob off an HTTP/1.1 connection in pieces into an `OciBlobReceiver`.
# =============================================================================
#
# The connector is http_core's `ScriptedConnector`: an in-process stream that
# replays the server's bytes, opens no socket and looks no name up. It is
# made with `with_stream_tls`, so it reports itself as the TLS connection an
# `https://` registry URL needs; the bytes it replays are the plaintext the
# TLS layer would hand up.
#
#   (1) a 2xx body larger than one piece, delivered by the stream in small
#       reads, reaches the receiver whole; the returned response holds the
#       status and the lifted headers and no body;
#   (2) a non-2xx answer returns its status and body, and the receiver gets
#       nothing;
#   (3) through `OciPuller`, a body that does not hash to its digest is
#       refused and nothing is kept;
#   (4) `send`, which the pull uses for manifests, configs and tokens: a
#       bodiless GET returns the body whole, and a PUT with a body sends it
#       and returns the answer's status and `Location`.
# =============================================================================

from std.os.path import isfile
from std.pathlib import Path
from std.tempfile import mkdtemp
from std.testing import assert_equal, assert_false, assert_raises, assert_true

from http_core.codec.types import HTTP_METHOD_GET, HTTP_METHOD_PUT
from http_core.transport.scripted import ScriptedConnector, ScriptedStream

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime

from oci.oci_auth import OciAuth
from oci.oci_blob_receiver import BLOB_PARTIAL_SUFFIX, OciBlobReceiver
from oci.oci_digest import digest_of_bytes
from oci.oci_pull import OciPuller
from oci.oci_pull_manifest import MEDIA_TYPE_OCI_LAYER_TAR_GZIP, OciBlobDescriptor
from oci.oci_transport import OCI_BLOB_PIECE_BYTES, HttpOciTransport, OciRequest

# The runtime the test passes to every registry call: the program's own.
comptime _RT = BlockingRuntime[NoopSink]

comptime _HOST: String = "registry.example.com"
comptime _REPO: String = "team/app"


def _layer_bytes(seed: Int) -> List[UInt8]:
    """A body one piece and a half long, so it crosses a piece boundary."""
    var out = List[UInt8]()
    for i in range(OCI_BLOB_PIECE_BYTES + OCI_BLOB_PIECE_BYTES // 2):
        out.append(UInt8((i * 7 + seed) % 251))
    return out^


def _reply(status_line: String, var body: List[UInt8]) -> ScriptedConnector:
    var head = (
        String("HTTP/1.1 ") + status_line + String("\r\nContent-Length: ")
        + String(len(body))
        + String("\r\nDocker-Content-Digest: ") + digest_of_bytes(Span(body))
        + String("\r\n\r\n")
    )
    var script = List[UInt8]()
    var raw = head.as_bytes()
    for i in range(len(raw)):
        script.append(raw[i])
    for i in range(len(body)):
        script.append(body[i])
    var stream = ScriptedStream.from_read_script(script^)
    stream.set_max_read_per_call(1000)
    return ScriptedConnector.with_stream_tls(stream^)


def _serves_layer(host: String) -> ScriptedConnector:
    return _reply(String("200 OK"), _layer_bytes(1))


def _serves_other_bytes(host: String) -> ScriptedConnector:
    return _reply(String("200 OK"), _layer_bytes(2))


def _serves_not_found(host: String) -> ScriptedConnector:
    var body = List[UInt8]()
    var text = String("not here!")
    var raw = text.as_bytes()
    for i in range(len(raw)):
        body.append(raw[i])
    return _reply(String("404 Not Found"), body^)


def _serves_created(host: String) -> ScriptedConnector:
    var head = String(
        "HTTP/1.1 201 Created\r\nLocation: /v2/team/app/blobs/x\r\nContent-Length: 0\r\n\r\n"
    )
    var script = List[UInt8]()
    var raw = head.as_bytes()
    for i in range(len(raw)):
        script.append(raw[i])
    return ScriptedConnector.with_stream_tls(ScriptedStream.from_read_script(script^))


def _descriptor(data: List[UInt8]) -> OciBlobDescriptor:
    return OciBlobDescriptor(
        String(MEDIA_TYPE_OCI_LAYER_TAR_GZIP), digest_of_bytes(Span(data)), len(data)
    )


def _get(digest: String) -> OciRequest:
    return OciRequest(
        HTTP_METHOD_GET, String(_HOST), String("/v2/") + _REPO + String("/blobs/") + digest
    )


def test_a_body_larger_than_a_piece_reaches_the_receiver_whole() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var data = _layer_bytes(1)
    var transport = HttpOciTransport[ScriptedConnector](_serves_layer)
    var path = mkdtemp() + String("/layer")
    var receiver = OciBlobReceiver(_descriptor(data), path.copy())
    var response = transport.fetch_into[_RT](
        _get(digest_of_bytes(Span(data))), receiver, rt.reactor()
    )
    assert_equal(response.status, 200)
    assert_equal(len(response.body), 0, "the body went to the receiver, not the response")
    assert_equal(response.header(String("docker-content-digest")), digest_of_bytes(Span(data)))
    assert_equal(receiver.received_bytes(), len(data), "every byte reached the receiver")
    receiver.finish()
    assert_true(Path(path).read_bytes() == data, "the file holds the body")
    assert_false(isfile(path + BLOB_PARTIAL_SUFFIX), "no partial file is left")
    print("  test_a_body_larger_than_a_piece_reaches_the_receiver_whole: PASS")


def test_an_error_answer_keeps_its_body_and_gives_the_receiver_nothing() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var data = _layer_bytes(1)
    var transport = HttpOciTransport[ScriptedConnector](_serves_not_found)
    var path = mkdtemp() + String("/layer")
    var receiver = OciBlobReceiver(_descriptor(data), path.copy())
    var response = transport.fetch_into[_RT](
        _get(digest_of_bytes(Span(data))), receiver, rt.reactor()
    )
    assert_equal(response.status, 404)
    assert_equal(String(unsafe_from_utf8=Span(response.body)), String("not here!"))
    assert_equal(receiver.received_bytes(), 0, "an error body is not the blob")
    receiver.abandon()
    assert_false(isfile(path), "nothing is kept")
    assert_false(isfile(path + BLOB_PARTIAL_SUFFIX), "no partial file is left")
    print("  test_an_error_answer_keeps_its_body_and_gives_the_receiver_nothing: PASS")


def test_a_substituted_body_over_http_is_refused_and_not_kept() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var data = _layer_bytes(1)
    var puller = OciPuller[HttpOciTransport[ScriptedConnector]](
        HttpOciTransport[ScriptedConnector](_serves_other_bytes),
        String(_HOST),
        String(_REPO),
        OciAuth.none(),
    )
    var path = mkdtemp() + String("/layer")
    with assert_raises(
        contains=String("was served as bytes that hash to ") + digest_of_bytes(Span(_layer_bytes(2)))
    ):
        puller.fetch_blob[_RT](_descriptor(data), path, rt.reactor())
    assert_false(isfile(path), "nothing is at the path")
    assert_false(isfile(path + BLOB_PARTIAL_SUFFIX), "no partial file is left")
    print("  test_a_substituted_body_over_http_is_refused_and_not_kept: PASS")


def test_send_returns_a_body_and_sends_one() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var data = _layer_bytes(1)
    var reader = HttpOciTransport[ScriptedConnector](_serves_layer)
    var got = reader.send[_RT](_get(digest_of_bytes(Span(data))), rt.reactor())
    assert_equal(got.status, 200)
    assert_true(got.body == data, "a bodiless GET returns the body whole")

    var writer = HttpOciTransport[ScriptedConnector](_serves_created)
    var put = OciRequest(HTTP_METHOD_PUT, String(_HOST), String("/v2/team/app/blobs/uploads/s?digest=x"))
    put.with_body(_layer_bytes(3))
    var answer = writer.send[_RT](put^, rt.reactor())
    assert_equal(answer.status, 201)
    assert_equal(answer.header(String("location")), String("/v2/team/app/blobs/x"))
    assert_equal(len(answer.body), 0)
    print("  test_send_returns_a_body_and_sends_one: PASS")


def main() raises:
    test_a_body_larger_than_a_piece_reaches_the_receiver_whole()
    test_an_error_answer_keeps_its_body_and_gives_the_receiver_nothing()
    test_a_substituted_body_over_http_is_refused_and_not_kept()
    test_send_returns_a_body_and_sends_one()
    print("test_oci_pull_http_transport: ALL PASS")
