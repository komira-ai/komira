# The messages of a file that declares a service, generated with
# `messages_only` against the message runtime alone.
from proto_codec import PbDecoder, PbEncoder
from svc_messages_proto.svc import PingRequest, PingResponse
from std.testing import assert_equal


def main() raises:
    var req = PingRequest(text=String("hi"))
    var enc = PbEncoder()
    req.encode(enc)
    assert_equal(enc.hex(), "0a 02 68 69")

    var resp = PingResponse(text=String("hi"), count=Int64(300))
    var out = PbEncoder()
    resp.encode(out)
    assert_equal(out.hex(), "0a 02 68 69 10 ac 02")
    var dec = PbDecoder(out.buf)
    var back = PingResponse.decode(dec)
    assert_equal(back.text, "hi")
    assert_equal(String(back.count), "300")
    print("test_svc: PASS")
