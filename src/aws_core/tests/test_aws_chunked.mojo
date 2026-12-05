# =============================================================================
# aws_core/tests/test_aws_chunked.mojo
# =============================================================================
#
# The aws-chunked decoder against AWS's published streaming examples, and
# every way a body can be wrong.
#
# The signed example is the one of the S3 documentation "Signature
# calculations for the Authorization header: transferring payload in
# multiple chunks": a PUT of 66560 bytes of `a`, signed at the
# documentation's own time (_NOW) with its example key, whose head
# signature (the seed) is 4f232c43... and whose chunks are signed ad80c730...,
# 0055627c... and b6c6ea8a.... The head is verified here, and its chain
# checks the body. The trailer example ("... including trailing headers")
# has the seed 106e2a8a..., three chunks, and a signed
# x-amz-checksum-crc32c trailer; its chain is made from the seed. The same
# signatures are asserted by the AWS SDK for Rust's own tests of its signer.
#
# Every body is fed in pieces of 1 byte, 7 bytes, 4096 bytes and whole, so
# a line, a signature or a chunk cut anywhere decodes the same.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from aws_core import (
    AWS_CHUNKED_SIGNED,
    AWS_CHUNKED_SIGNED_TRAILER,
    AWS_CHUNKED_UNSIGNED_TRAILER,
    AwsChunkedDecoder,
    AwsChunkedFraming,
    AwsCredential,
    Header,
    SigV4ChunkChain,
    SigV4SigningContext,
    SigV4VerifyContext,
    amz_date_from_unix,
    aws_chunked_framing,
    derive_signing_key,
    sigv4_claim,
    sigv4_verify,
)

comptime _KEY = "AKIAIOSFODNN7EXAMPLE"
comptime _SECRET = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
# The examples' signing time, as a Unix time; their X-Amz-Date and the day
# of their scope are written from it.
comptime _NOW = 1369353600
comptime _TARGET = "/examplebucket/chunkObject.txt"

comptime _SEED = "4f232c4386841ef735655705268965c44a0e4690baa4adea153f7db9fa80a0a9"
comptime _SIG1 = "ad80c730a21e5b8d04586a2213dd63b9a0e99e0e2307b0ade35a65485a288648"
comptime _SIG2 = "0055627c9e194cb4542bae2aa5492e3c1575bbb81b612b7d234b86a503ef5497"
comptime _SIG3 = "b6c6ea8a5354eaf15b3cb7646744f4275b71ea724fed81ceb9323e279d449df9"

comptime _T_SEED = "106e2a8a18243abcf37539882f36619c00e2dfc72633413f02d3b74544bfeb8e"
comptime _T_SIG1 = "b474d8862b1487a5145d686f57f013e54db672cee1c953b3010fb58501ef5aa2"
comptime _T_SIG2 = "1c1344b170168f8e65b41376b44b20fe354e373826ccbbe2c1d40a8cae51e5c7"
comptime _T_SIG3 = "2ca2aba2005185cf7159c6277faf83795951dd77a3a99e6e65d5c9f85863f992"
comptime _T_TRAILER = "d81f82fc3505edab99d459891051a732e8730629a2e4a59689829ca17fe2e435"
comptime _CRC32C = "x-amz-checksum-crc32c"

comptime _MISMATCH = (
    "SignatureDoesNotMatch: The request signature does not match the one"
    " calculated from the request."
)


def _date() raises -> String:
    return amz_date_from_unix(_NOW)


def _scope() raises -> String:
    return String(_date()[byte = 0:8]) + "/us-east-1/s3/aws4_request"


def _malformed(text: String) -> String:
    return "InvalidRequest: The aws-chunked body is malformed: " + text + "."


# -----------------------------------------------------------------------------
# Wires
# -----------------------------------------------------------------------------


def _add(mut wire: List[UInt8], text: String):
    var b = text.as_bytes()
    for i in range(len(b)):
        wire.append(b[i])


def _add_a(mut wire: List[UInt8], n: Int):
    for _ in range(n):
        wire.append(UInt8(0x61))


def _signed_wire(sig1: String = _SIG1, sig2: String = _SIG2, sig3: String = _SIG3) -> List[UInt8]:
    """The documentation's body: 65536 and 1024 bytes of `a`, then the end."""
    var w = List[UInt8]()
    _add(w, "10000;chunk-signature=" + sig1 + "\r\n")
    _add_a(w, 65536)
    _add(w, "\r\n400;chunk-signature=" + sig2 + "\r\n")
    _add_a(w, 1024)
    _add(w, "\r\n0;chunk-signature=" + sig3 + "\r\n\r\n")
    return w^


def _trailer_wire(trailer_lines: String) -> List[UInt8]:
    var w = List[UInt8]()
    _add(w, "10000;chunk-signature=" + String(_T_SIG1) + "\r\n")
    _add_a(w, 65536)
    _add(w, "\r\n400;chunk-signature=" + String(_T_SIG2) + "\r\n")
    _add_a(w, 1024)
    _add(w, "\r\n0;chunk-signature=" + String(_T_SIG3) + "\r\n")
    _add(w, trailer_lines)
    return w^


def _signed_trailer_lines() -> String:
    return (
        String(_CRC32C)
        + ":sOO8/Q==\r\nx-amz-trailer-signature:"
        + _T_TRAILER
        + "\r\n\r\n"
    )


def _wire(text: String) -> List[UInt8]:
    var w = List[UInt8]()
    _add(w, text)
    return w^


# -----------------------------------------------------------------------------
# Framings and chains
# -----------------------------------------------------------------------------


def _doc_headers() raises -> List[Header]:
    """The head of the documentation's signed PUT."""
    var h = List[Header]()
    h.append(Header(String("Host"), String("s3.amazonaws.com")))
    h.append(Header(String("x-amz-date"), _date()))
    h.append(Header(String("x-amz-storage-class"), String("REDUCED_REDUNDANCY")))
    h.append(
        Header(
            String("Authorization"),
            "AWS4-HMAC-SHA256 Credential="
            + String(_KEY)
            + "/"
            + _scope()
            + ",SignedHeaders=content-encoding;content-length;host;"
            + "x-amz-content-sha256;x-amz-date;x-amz-decoded-content-length;"
            + "x-amz-storage-class,Signature="
            + _SEED,
        )
    )
    h.append(Header(String("x-amz-content-sha256"), String(AWS_CHUNKED_SIGNED)))
    h.append(Header(String("Content-Encoding"), String("aws-chunked")))
    h.append(Header(String("x-amz-decoded-content-length"), String("66560")))
    h.append(Header(String("Content-Length"), String("66824")))
    return h^


def _doc_chain() raises -> SigV4ChunkChain:
    """The chain of the documentation's PUT, from its verified head."""
    var headers = _doc_headers()
    var ctx = SigV4VerifyContext(
        String("us-east-1"),
        String("s3"),
        _NOW,
        normalize_path=False,
        uri_encode_path=False,
    )
    var claim = sigv4_claim(String(_TARGET), headers)
    var verified = sigv4_verify(
        claim,
        String("PUT"),
        String(_TARGET),
        headers,
        String(AWS_CHUNKED_SIGNED),
        String(_SECRET),
        ctx,
    )
    assert_equal(verified.signature, _SEED)
    return verified.chunk_chain()


def _key() raises -> Array[UInt8, 32]:
    return derive_signing_key(
        SigV4SigningContext(
            AwsCredential(String(_KEY), String(_SECRET), String("")),
            String("us-east-1"),
            String("s3"),
            _date(),
        )
    )


def _trailer_chain() raises -> SigV4ChunkChain:
    return SigV4ChunkChain(_key(), _date(), _scope(), String(_T_SEED))


def _framing(signed: Bool, trailer: String, length: Int = 66560) -> AwsChunkedFraming:
    var t = Optional[String]()
    if trailer.byte_length() > 0:
        t = trailer
    return AwsChunkedFraming(signed, t^, length)


# -----------------------------------------------------------------------------
# Decoding
# -----------------------------------------------------------------------------


@fieldwise_init
struct _Outcome(Movable):
    var data: List[UInt8]
    var checksum: String
    var refusal: String


def _decode(
    framing: AwsChunkedFraming,
    chain: Optional[SigV4ChunkChain],
    wire: List[UInt8],
    piece: Int,
    max_line: Int = 4096,
) -> _Outcome:
    """Feeds `wire` in pieces of `piece` bytes, then finishes."""
    var out = _Outcome(List[UInt8](), String(""), String(""))
    try:
        var dec = AwsChunkedDecoder(framing, chain.copy(), max_line)
        var s = 0
        var all = Span(wire)
        while s < len(wire):
            var e = min(len(wire), s + piece)
            var p = all[s:e]
            var at = 0
            while at < len(p):
                var data = dec.next_data(p, at)
                for i in range(len(data)):
                    out.data.append(data[i])
            s = e
        var sum = dec.finish()
        if sum:
            out.checksum = sum.value()
    except e:
        out.refusal = String(e)
    return out^


def _pieces() -> List[Int]:
    var p = List[Int]()
    p.append(1)
    p.append(7)
    p.append(4096)
    p.append(1 << 20)
    return p^


def _all_a(data: List[UInt8], n: Int) -> Bool:
    if len(data) != n:
        return False
    for i in range(n):
        if data[i] != UInt8(0x61):
            return False
    return True


def _refused_in_every_piece_size(
    framing: AwsChunkedFraming,
    chain: Optional[SigV4ChunkChain],
    wire: List[UInt8],
    want: String,
    max_line: Int = 4096,
) raises:
    var sizes = _pieces()
    for k in range(len(sizes)):
        var got = _decode(framing, chain, wire, sizes[k], max_line)
        assert_equal(got.refusal, want, "pieces of " + String(sizes[k]))


# -----------------------------------------------------------------------------
# AWS's examples decode
# -----------------------------------------------------------------------------


def test_signed_example_decodes() raises:
    var chain = Optional[SigV4ChunkChain](_doc_chain())
    var sizes = _pieces()
    for k in range(len(sizes)):
        var got = _decode(_framing(True, ""), chain, _signed_wire(), sizes[k])
        assert_equal(got.refusal, "", "pieces of " + String(sizes[k]))
        assert_true(_all_a(got.data, 66560))
        assert_equal(got.checksum, "")


def test_signed_trailer_example_decodes() raises:
    var chain = Optional[SigV4ChunkChain](_trailer_chain())
    var sizes = _pieces()
    for k in range(len(sizes)):
        var got = _decode(
            _framing(True, _CRC32C), chain, _trailer_wire(_signed_trailer_lines()), sizes[k]
        )
        assert_equal(got.refusal, "", "pieces of " + String(sizes[k]))
        assert_true(_all_a(got.data, 66560))
        assert_equal(got.checksum, "sOO8/Q==")


def test_unsigned_trailer_decodes() raises:
    # minio-go ends the checksum line with LF alone, and one more CR LF
    # may follow the end.
    var texts = List[String]()
    texts.append("5\r\nhello\r\n0\r\n" + String(_CRC32C) + ":abc=\r\n\r\n")
    texts.append("5\r\nhello\r\n0\r\n" + String(_CRC32C) + ":abc=\n\r\n")
    texts.append("5\r\nhello\r\n0\r\nX-Amz-Checksum-CRC32C : abc=\r\n\r\n\r\n")
    for t in range(len(texts)):
        var sizes = _pieces()
        for k in range(len(sizes)):
            var got = _decode(
                _framing(False, _CRC32C, 5), None, _wire(texts[t]), sizes[k]
            )
            assert_equal(got.refusal, "", texts[t])
            assert_equal(String(unsafe_from_utf8=Span(got.data)), "hello")
            assert_equal(got.checksum, "abc=")


def test_unsigned_framing_ignores_a_chain() raises:
    var got = _decode(
        _framing(False, _CRC32C, 5),
        Optional[SigV4ChunkChain](_trailer_chain()),
        _wire("5\r\nhello\r\n0\r\n" + String(_CRC32C) + ":abc=\r\n\r\n"),
        7,
    )
    assert_equal(got.refusal, "")


# -----------------------------------------------------------------------------
# A changed or moved chunk
# -----------------------------------------------------------------------------


def test_changed_data_byte_is_refused() raises:
    var chain = Optional[SigV4ChunkChain](_doc_chain())
    var positions = List[Int]()
    positions.append(88)  # the first byte of the first chunk's data
    positions.append(88 + 65535)  # its last byte
    positions.append(88 + 65538 + 86)  # the first byte of the second chunk
    for i in range(len(positions)):
        var w = _signed_wire()
        w[positions[i]] = UInt8(0x62)
        _refused_in_every_piece_size(_framing(True, ""), chain, w, _MISMATCH)


def test_changed_or_moved_signature_is_refused() raises:
    var chain = Optional[SigV4ChunkChain](_doc_chain())
    var one = String(String(_SIG1)[byte = 0:63]) + "9"
    _refused_in_every_piece_size(_framing(True, ""), chain, _signed_wire(sig1=one), _MISMATCH)
    _refused_in_every_piece_size(_framing(True, ""), chain, _signed_wire(sig3=_SIG2), _MISMATCH)
    # The chunks in another order: each signature covers the one before it.
    _refused_in_every_piece_size(
        _framing(True, ""), chain, _signed_wire(sig1=_SIG2, sig2=_SIG1), _MISMATCH
    )
    # Not 64 hex digits.
    _refused_in_every_piece_size(
        _framing(True, ""), chain, _signed_wire(sig2=String(String(_SIG2)[byte = 0:63])), _MISMATCH
    )
    _refused_in_every_piece_size(
        _framing(True, ""), chain, _signed_wire(sig2=String("z") + String(String(_SIG2)[byte = 1:])), _MISMATCH
    )
    # A chain from another seed checks nothing of this body.
    _refused_in_every_piece_size(
        _framing(True, ""), Optional[SigV4ChunkChain](_trailer_chain()), _signed_wire(), _MISMATCH
    )


def test_signed_trailer_refusals() raises:
    var chain = Optional[SigV4ChunkChain](_trailer_chain())
    var f = _framing(True, _CRC32C)
    # The checksum changed under its signature.
    _refused_in_every_piece_size(
        f,
        chain,
        _trailer_wire(String(_CRC32C) + ":sOO8/Q=A\r\nx-amz-trailer-signature:" + _T_TRAILER + "\r\n\r\n"),
        _MISMATCH,
    )
    # No trailer signature.
    _refused_in_every_piece_size(
        f, chain, _trailer_wire(String(_CRC32C) + ":sOO8/Q==\r\n\r\n"), _MISMATCH
    )
    # A trailer signature that is not hex.
    _refused_in_every_piece_size(
        f,
        chain,
        _trailer_wire(String(_CRC32C) + ":sOO8/Q==\r\nx-amz-trailer-signature:xyz\r\n\r\n"),
        _MISMATCH,
    )
    # A second trailer signature.
    _refused_in_every_piece_size(
        f,
        chain,
        _trailer_wire(
            String(_CRC32C)
            + ":sOO8/Q==\r\nx-amz-trailer-signature:"
            + _T_TRAILER
            + "\r\nx-amz-trailer-signature:"
            + _T_TRAILER
            + "\r\n\r\n"
        ),
        _malformed("a line of the trailer is not the one x-amz-trailer announced"),
    )


# -----------------------------------------------------------------------------
# Framing that is wrong
# -----------------------------------------------------------------------------


def test_malformed_bodies_are_refused() raises:
    var f = _framing(False, "", 5)
    _refused_in_every_piece_size(f, None, _wire("5x\r\nhello\r\n0\r\n\r\n"), _malformed("the size of a chunk is not a number"))
    _refused_in_every_piece_size(f, None, _wire("\r\nhello\r\n0\r\n\r\n"), _malformed("the size of a chunk is not a number"))
    _refused_in_every_piece_size(f, None, _wire("10000000000000000\r\n"), _malformed("the size of a chunk is not a number"))
    _refused_in_every_piece_size(f, None, _wire("5\nhello\r\n0\r\n\r\n"), _malformed("a line is not ended by CR LF"))
    _refused_in_every_piece_size(f, None, _wire("5\r\nhelloX\r\n0\r\n\r\n"), _malformed("a chunk is not followed by CR LF"))
    _refused_in_every_piece_size(f, None, _wire("5\r\nhello\r\n0\r\n\r\nX"), _malformed("bytes follow the end of the trailer"))
    _refused_in_every_piece_size(f, None, _wire("5\r\nhello\r\n0\r\nx-amz-meta-a:b\r\n\r\n"), _malformed("a line of the trailer is not the one x-amz-trailer announced"))
    _refused_in_every_piece_size(f, None, _wire("5\r\nhello\r\n0\r\nx" + chr(1) + "y\r\n\r\n"), _malformed("a line of the trailer is not text"))
    # A signed stream's chunk with no signature.
    _refused_in_every_piece_size(
        _framing(True, ""),
        Optional[SigV4ChunkChain](_doc_chain()),
        _wire("10000\r\n"),
        _malformed("a chunk has no chunk-signature"),
    )


def test_line_limit() raises:
    var f = _framing(False, "", 5)
    var w = _wire("5\r\nhello\r\n0\r\n\r\n")
    # The longest line, "5\r\n" (3 bytes), fits a limit of 3 and not of 2.
    var sizes = _pieces()
    for k in range(len(sizes)):
        assert_equal(_decode(f, None, w, sizes[k], 3).refusal, "")
    _refused_in_every_piece_size(f, None, w, _malformed("a line is longer than the decoder's limit"), 2)
    # A line with no end is refused once it passes the limit.
    _refused_in_every_piece_size(
        f, None, _wire("00000000000000000000"), _malformed("a line is longer than the decoder's limit"), 16
    )


def test_lengths() raises:
    var f = _framing(False, "", 4)
    _refused_in_every_piece_size(
        f,
        None,
        _wire("5\r\nhello\r\n0\r\n\r\n"),
        "IncompleteBody: The body has more data than x-amz-decoded-content-length says.",
    )
    _refused_in_every_piece_size(
        _framing(False, "", 6),
        None,
        _wire("5\r\nhello\r\n0\r\n\r\n"),
        "IncompleteBody: The body decoded to 5 bytes, and x-amz-decoded-content-length says 6.",
    )
    var ended = "IncompleteBody: The aws-chunked body ended before its last chunk and trailer."
    _refused_in_every_piece_size(_framing(False, "", 5), None, _wire("5\r\nhel"), ended)
    _refused_in_every_piece_size(_framing(False, "", 5), None, _wire("5\r\nhello\r\n0\r\n"), ended)
    _refused_in_every_piece_size(_framing(False, "", 5), None, _wire(""), ended)
    # The signed example cut one byte short.
    var w = _signed_wire()
    _ = w.pop()
    _refused_in_every_piece_size(_framing(True, ""), Optional[SigV4ChunkChain](_doc_chain()), w, ended)


def test_missing_trailer_is_refused() raises:
    _refused_in_every_piece_size(
        _framing(False, _CRC32C, 5),
        None,
        _wire("5\r\nhello\r\n0\r\n\r\n"),
        "InvalidRequest: The trailer x-amz-checksum-crc32c that x-amz-trailer announced is not in the body.",
    )
    _refused_in_every_piece_size(
        _framing(False, _CRC32C, 5),
        None,
        _wire("5\r\nhello\r\n0\r\n" + String(_CRC32C) + ":a\r\n" + String(_CRC32C) + ":b\r\n\r\n"),
        _malformed("a line of the trailer is not the one x-amz-trailer announced"),
    )


def test_signed_framing_needs_a_chain() raises:
    var got = _decode(_framing(True, ""), None, _signed_wire(), 4096)
    assert_equal(
        got.refusal,
        "NotImplemented: A signed aws-chunked body needs the chain of its request's signature.",
    )


# -----------------------------------------------------------------------------
# The head's framing
# -----------------------------------------------------------------------------


def _framing_of(headers: List[Header]) -> String:
    """The framing as text, "none", or the refusal."""
    try:
        var f = aws_chunked_framing(headers)
        if not f:
            return String("none")
        ref v = f.value()
        var t = String("-")
        if v.trailer:
            t = v.trailer.value()
        return String("signed=") + String(v.signed) + " trailer=" + t + " length=" + String(v.decoded_length)
    except e:
        return String(e)


def _head(sha: String, length: String = "", trailer: String = "") -> List[Header]:
    var h = List[Header]()
    h.append(Header(String("X-Amz-Content-Sha256"), sha))
    if length.byte_length() > 0:
        h.append(Header(String("X-Amz-Decoded-Content-Length"), length))
    if trailer.byte_length() > 0:
        h.append(Header(String("X-Amz-Trailer"), trailer))
    return h^


def test_framing_from_the_head() raises:
    assert_equal(_framing_of(_head(String(AWS_CHUNKED_SIGNED), String("66560"))), "signed=True trailer=- length=66560")
    assert_equal(
        _framing_of(_head(String(AWS_CHUNKED_SIGNED_TRAILER), String("0"), String(" X-Amz-Checksum-SHA256 "))),
        "signed=True trailer=x-amz-checksum-sha256 length=0",
    )
    assert_equal(
        _framing_of(_head(String(AWS_CHUNKED_UNSIGNED_TRAILER), String("7"), String("x-amz-checksum-crc64nvme"))),
        "signed=False trailer=x-amz-checksum-crc64nvme length=7",
    )
    assert_equal(_framing_of(_head(String("UNSIGNED-PAYLOAD"))), "none")
    assert_equal(_framing_of(List[Header]()), "none")
    assert_equal(
        _framing_of(_head(String("STREAMING-AWS4-ECDSA-P256-SHA256-PAYLOAD"), String("1"))),
        "NotImplemented: The payload type STREAMING-AWS4-ECDSA-P256-SHA256-PAYLOAD is not supported.",
    )
    assert_equal(
        _framing_of(_head(String(AWS_CHUNKED_SIGNED))),
        "MissingContentLength: An aws-chunked body needs x-amz-decoded-content-length.",
    )
    assert_equal(
        _framing_of(_head(String(AWS_CHUNKED_SIGNED), String("-1"))),
        "InvalidArgument: x-amz-decoded-content-length is not a length.",
    )
    var no_checksum = (
        "InvalidRequest: x-amz-trailer must name one checksum"
        " (x-amz-checksum-crc32, -crc32c, -crc64nvme, -sha1 or -sha256) for a"
        " body with a trailer."
    )
    assert_equal(_framing_of(_head(String(AWS_CHUNKED_UNSIGNED_TRAILER), String("1"))), no_checksum)
    assert_equal(
        _framing_of(_head(String(AWS_CHUNKED_UNSIGNED_TRAILER), String("1"), String("x-amz-checksum-md5"))),
        no_checksum,
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
