# =============================================================================
# body.mojo -- a request body, read once, hashed as it passes, then checked
# =============================================================================
#
# A body is read from the connection in pieces and handed to the store as it
# arrives (a `ChunkSource`): never held whole, hashed in the same pass. What
# the body is checked against is settled from the request head before a
# byte of it is read (`body_check`):
#
#   x-amz-content-sha256   the signed payload hash: a hex SHA-256 is checked
#                          against the body (400 XAmzContentSHA256Mismatch);
#                          UNSIGNED-PAYLOAD checks nothing; a STREAMING-*
#                          type is an aws-chunked body (below), accepted only
#                          as the data of an object or a part (else 501).
#   x-amz-checksum-<algo>  one of crc32, crc32c, sha1, sha256, in base64:
#                          checked against the data (400 BadDigest); a value
#                          that is not one is 400 InvalidDigest, two such
#                          headers 400 InvalidRequest, crc64nvme 501.
#   Content-MD5            501: this server has no MD5, and checking nothing
#                          would answer success for a body it did not check.
#   Content-Length         required (411 MissingContentLength): S3 refuses a
#                          body of no stated length.
#
# AWS-CHUNKED. aws_core's decoder (`AwsChunkedDecoder`) takes the wire body a
# piece at a time and gives back the data; it checks each chunk's signature
# against the chain seeded by the request's own signature
# (STREAMING-AWS4-HMAC-SHA256-PAYLOAD[-TRAILER]), the decoded length the
# request announced, and the trailer's framing. A trailer checksum is then
# checked against the data as a header one is. Its refusals are answered
# with its codes (SignatureDoesNotMatch, IncompleteBody, InvalidRequest).
#
# FAILURE. A check that fails at the end of the body raises from
# `read_chunk`, so the store writes nothing (objectstore's ChunkSource
# contract) and re-raises; `failure` then holds the S3 error to answer. A
# body the client ends early or lets stall is IncompleteBody and the store
# keeps nothing; http_server then drops the connection without sending an
# answer.
#
# Pointer-free in its interface: `RequestBody` is built from a reference to
# the round's `RequestBodyReader` and keeps it in a private `Pointer` with
# that reference's concrete origin (the handler's argument), which outlives
# every call the store makes.
# =============================================================================

from std.memory import Pointer

from aws_core import (
    AwsChunkedDecoder,
    AwsChunkedFraming,
    Header,
    SigV4ChunkChain,
    UNSIGNED_PAYLOAD,
    aws_chunked_framing,
)
from crypto import Sha1, Sha256
from encoding import base64_decode, hex_decode
from hashing import crc32c_append
from http_server.request_body import RequestBodyReader
from objectstore.refined_store import ChunkSource
from objectstore.types import StoreError

from .auth import header_value
from .s3_error import S3Error

comptime ALGO_NONE: UInt8 = 0
comptime ALGO_CRC32: UInt8 = 1
comptime ALGO_CRC32C: UInt8 = 2
comptime ALGO_SHA1: UInt8 = 3
comptime ALGO_SHA256: UInt8 = 4

comptime _CHUNK_LINE_BYTES = 4096
"""The longest line of an aws-chunked body: a chunk's size and signature,
or a trailer line."""


def checksum_algo(header: String) -> UInt8:
    """The algorithm of the checksum header `header` (lower case), or
    ALGO_NONE when it is not one this server computes."""
    if header == "x-amz-checksum-crc32":
        return ALGO_CRC32
    if header == "x-amz-checksum-crc32c":
        return ALGO_CRC32C
    if header == "x-amz-checksum-sha1":
        return ALGO_SHA1
    if header == "x-amz-checksum-sha256":
        return ALGO_SHA256
    return ALGO_NONE


def _digest_bytes(algo: UInt8) -> Int:
    if algo == ALGO_SHA1:
        return 20
    if algo == ALGO_SHA256:
        return 32
    return 4


struct BodyCheck(Copyable, Movable):
    """What a body is checked against (module header), settled from the head.

    `length` is the Content-Length (the wire length of an aws-chunked body).
    `content_sha256` is the 32-byte digest x-amz-content-sha256 names, empty
    when it names none. `checksum_header` and `checksum_want` are the one
    checksum header and its decoded value; `checksum_algo` is its algorithm,
    or the trailer's when the checksum comes in an aws-chunked trailer
    (`checksum_want` is then empty until the trailer is read). `framing` is
    the aws-chunked framing, when the body is aws-chunked."""

    var length: Int
    var content_sha256: List[UInt8]
    var checksum_algo: UInt8
    var checksum_header: String
    var checksum_want: List[UInt8]
    var framing: Optional[AwsChunkedFraming]

    def __init__(out self, length: Int):
        self.length = length
        self.content_sha256 = List[UInt8]()
        self.checksum_algo = ALGO_NONE
        self.checksum_header = String("")
        self.checksum_want = List[UInt8]()
        self.framing = Optional[AwsChunkedFraming]()


def _content_length(headers: List[Header]) raises S3Error -> Int:
    var named = header_value(headers, String("content-length"))
    if not named:
        raise S3Error(String("MissingContentLength"), String("You must provide the Content-Length HTTP header."))
    var text = named.value()
    var b = text.as_bytes()
    if len(b) == 0 or len(b) > 18:
        raise S3Error.invalid_argument(String("The Content-Length header is not a length."))
    var n = 0
    for i in range(len(b)):
        if b[i] < UInt8(ord("0")) or b[i] > UInt8(ord("9")):
            raise S3Error.invalid_argument(String("The Content-Length header is not a length."))
        n = n * 10 + Int(b[i]) - ord("0")
    return n


def _is_hex64(text: String) -> Bool:
    var b = text.as_bytes()
    if len(b) != 64:
        return False
    for i in range(len(b)):
        var c = b[i]
        var digit = c >= UInt8(ord("0")) and c <= UInt8(ord("9"))
        var lower = c >= UInt8(ord("a")) and c <= UInt8(ord("f"))
        var upper = c >= UInt8(ord("A")) and c <= UInt8(ord("F"))
        if not (digit or lower or upper):
            return False
    return True


def body_check(headers: List[Header], payload: String, data: Bool) raises S3Error -> BodyCheck:
    """What the body of a request with lower-case `headers` and signed
    `payload` hash is checked against (module header). `data` is True for
    the data of an object or a part, the one body aws-chunked may frame."""
    var check = BodyCheck(_content_length(headers))
    if header_value(headers, String("content-md5")):
        raise S3Error(
            String("NotImplemented"),
            String("This server does not check Content-MD5: send an x-amz-checksum-* header instead."),
        )
    if payload.startswith("STREAMING-"):
        if not data:
            raise S3Error.not_implemented(String("an aws-chunked body other than the data of an object or a part"))
        try:
            check.framing = aws_chunked_framing(headers)
        except e:
            raise S3Error(e.code, e.message)
        var trailer = check.framing.value().trailer
        if trailer:
            check.checksum_header = trailer.value()
            check.checksum_algo = checksum_algo(check.checksum_header)
            if check.checksum_algo == ALGO_NONE:
                raise S3Error.not_implemented(String("the checksum ") + check.checksum_header)
    elif payload != String(UNSIGNED_PAYLOAD):
        if not _is_hex64(payload):
            raise S3Error.invalid_argument(
                String("x-amz-content-sha256 must be UNSIGNED-PAYLOAD, a STREAMING- payload type or the hex SHA-256 of the body.")
            )
        try:
            check.content_sha256 = hex_decode(payload.lower())
        except:
            raise S3Error.internal()
    for h in headers:
        if not h.name.startswith("x-amz-checksum-"):
            continue
        if h.name == "x-amz-checksum-algorithm" or h.name == "x-amz-checksum-type" or h.name == "x-amz-checksum-mode":
            continue
        var algo = checksum_algo(h.name)
        if algo == ALGO_NONE:
            raise S3Error.not_implemented(String("the checksum ") + h.name)
        if check.checksum_algo != ALGO_NONE:
            raise S3Error(
                String("InvalidRequest"),
                String("Expecting a single x-amz-checksum- header. Multiple checksum Types are not allowed."),
            )
        var want: List[UInt8]
        try:
            want = base64_decode(String(h.value.strip()))
        except:
            raise _invalid_digest(h.name)
        if len(want) != _digest_bytes(algo):
            raise _invalid_digest(h.name)
        check.checksum_algo = algo
        check.checksum_header = h.name
        check.checksum_want = want^
    return check^


def _invalid_digest(header: String) -> S3Error:
    return S3Error(String("InvalidDigest"), String("The ") + header + " you specified is not valid.")


def _crc32_table() -> List[UInt32]:
    """The table of the CRC-32 S3 calls CRC32 (reflected polynomial
    0xEDB88320), which aws_core's `s3_crc32` computes over a whole buffer."""
    var table = List[UInt32](capacity=256)
    for n in range(256):
        var c = UInt32(n)
        for _ in range(8):
            if (c & UInt32(1)) != UInt32(0):
                c = UInt32(0xEDB88320) ^ (c >> UInt32(1))
            else:
                c = c >> UInt32(1)
        table.append(c)
    return table^


def _be32(v: UInt32) -> List[UInt8]:
    var out = List[UInt8]()
    out.append(UInt8((v >> UInt32(24)) & UInt32(0xFF)))
    out.append(UInt8((v >> UInt32(16)) & UInt32(0xFF)))
    out.append(UInt8((v >> UInt32(8)) & UInt32(0xFF)))
    out.append(UInt8(v & UInt32(0xFF)))
    return out^


struct _Sums(Movable):
    """The running hashes a body needs: the content SHA-256 and the one
    checksum algorithm, each only when checked."""

    var content: Optional[Sha256]
    var algo: UInt8
    var crc: UInt32
    var crc_table: List[UInt32]
    var sha1: Sha1
    var sha256: Sha256

    def __init__(out self, check: BodyCheck):
        self.content = Optional[Sha256]()
        if len(check.content_sha256) > 0:
            self.content = Optional[Sha256](Sha256())
        self.algo = check.checksum_algo
        self.crc = UInt32(0xFFFFFFFF) if self.algo == ALGO_CRC32 else UInt32(0)
        self.crc_table = _crc32_table() if self.algo == ALGO_CRC32 else List[UInt32]()
        self.sha1 = Sha1()
        self.sha256 = Sha256()

    def wire(mut self, data: Span[UInt8, _]):
        """Absorb bytes of the body as sent (the content hash's input)."""
        if self.content:
            self.content.value().update(data)

    def data(mut self, data: Span[UInt8, _]):
        """Absorb bytes of the object's data (the checksum's input)."""
        if self.algo == ALGO_CRC32:
            var c = self.crc
            for i in range(len(data)):
                c = self.crc_table[Int((c ^ UInt32(data[i])) & UInt32(0xFF))] ^ (c >> UInt32(8))
            self.crc = c
        elif self.algo == ALGO_CRC32C:
            self.crc = crc32c_append(self.crc, data)
        elif self.algo == ALGO_SHA1:
            self.sha1.update(data)
        elif self.algo == ALGO_SHA256:
            self.sha256.update(data)

    def content_digest(mut self) -> List[UInt8]:
        var d = List[UInt8](length=32, fill=UInt8(0))
        if self.content:
            self.content.value().finalize_into(Span(d))
        return d^

    def checksum(mut self) -> List[UInt8]:
        """The checksum of the data absorbed, as S3 encodes it before base64
        (a CRC big-endian)."""
        if self.algo == ALGO_CRC32:
            return _be32(self.crc ^ UInt32(0xFFFFFFFF))
        if self.algo == ALGO_CRC32C:
            return _be32(self.crc)
        if self.algo == ALGO_SHA1:
            var d = List[UInt8](length=20, fill=UInt8(0))
            self.sha1.finalize_into(Span(d))
            return d^
        var d = List[UInt8](length=32, fill=UInt8(0))
        self.sha256.finalize_into(Span(d))
        return d^


def _incomplete() -> S3Error:
    return S3Error(
        String("IncompleteBody"),
        String("You did not provide the number of bytes specified by the Content-Length HTTP header."),
    )


struct RequestBody[o: MutOrigin](ChunkSource):
    """A request's body as a `ChunkSource` (module header): read from the
    round's reader, hashed and checked as it passes. After a raise,
    `failure` holds the S3 error to answer."""

    var _reader: Pointer[RequestBodyReader, Self.o]
    var check: BodyCheck
    var sums: _Sums
    var decoder: Optional[AwsChunkedDecoder]
    var wire: List[UInt8]
    var wire_len: Int
    var wire_at: Int
    var done: Bool
    var failure: Optional[S3Error]

    def __init__(
        out self,
        ref [Self.o] reader: RequestBodyReader,
        var check: BodyCheck,
        piece_bytes: Int,
        var chain: Optional[SigV4ChunkChain],
    ) raises S3Error:
        self._reader = Pointer(to=reader)
        self.sums = _Sums(check)
        self.decoder = Optional[AwsChunkedDecoder]()
        self.wire = List[UInt8]()
        self.wire_len = 0
        self.wire_at = 0
        self.done = False
        self.failure = Optional[S3Error]()
        if check.framing:
            var framing = check.framing.value().copy()
            if not framing.signed:
                chain = Optional[SigV4ChunkChain]()
            try:
                self.decoder = Optional[AwsChunkedDecoder](AwsChunkedDecoder(framing^, chain^, _CHUNK_LINE_BYTES))
            except e:
                raise S3Error(e.code, e.message)
            self.wire = List[UInt8](length=max(piece_bytes, 1), fill=UInt8(0))
        self.check = check^

    def _fail(mut self, var err: S3Error) -> Error:
        """Record `err` as the answer and give the error that aborts the
        store's write."""
        var text = String(err)
        self.failure = Optional[S3Error](err^)
        return StoreError.bad_digest(String("s3_server: the request body was refused: ") + text).to_error()

    def _read_wire[d: Origin[mut=True]](mut self, dst: Span[UInt8, d]) raises -> Int:
        try:
            return self._reader[].read(dst)
        except:
            raise self._fail(_incomplete())

    def read_chunk[d: Origin[mut=True]](mut self, dst: Span[UInt8, d]) raises -> Int:
        if self.done:
            return 0
        if not self.decoder:
            var n = self._read_wire(dst)
            if n == 0:
                self._finish()
                return 0
            self.sums.wire(dst[0:n])
            self.sums.data(dst[0:n])
            return n
        while True:
            if self.wire_at < self.wire_len:
                var limit = min(self.wire_len, self.wire_at + len(dst))
                var at = self.wire_at
                var n = 0
                try:
                    var data = self.decoder.value().next_data(Span(self.wire)[0:limit], at)
                    n = len(data)
                    for i in range(n):
                        dst[i] = data[i]
                except e:
                    raise self._fail(S3Error(e.code, e.message))
                self.wire_at = at
                if n > 0:
                    self.sums.data(dst[0:n])
                    return n
                continue
            var got: Int
            try:
                got = self._reader[].read(Span(self.wire))
            except:
                raise self._fail(_incomplete())
            if got == 0:
                self._finish()
                return 0
            self.sums.wire(Span(self.wire)[0:got])
            self.wire_len = got
            self.wire_at = 0

    def _finish(mut self) raises:
        """The end of the body: the decoder's last checks, then the hashes
        against what the head named (module header)."""
        self.done = True
        if self.decoder:
            var trailer: Optional[String]
            try:
                trailer = self.decoder.value().finish()
            except e:
                raise self._fail(S3Error(e.code, e.message))
            if trailer:
                try:
                    self.check.checksum_want = base64_decode(String(trailer.value().strip()))
                except:
                    raise self._fail(_invalid_digest(self.check.checksum_header))
        if len(self.check.content_sha256) > 0 and self.sums.content_digest() != self.check.content_sha256:
            raise self._fail(
                S3Error(
                    String("XAmzContentSHA256Mismatch"),
                    String("The provided 'x-amz-content-sha256' header does not match what was computed."),
                )
            )
        if self.check.checksum_algo != ALGO_NONE and self.sums.checksum() != self.check.checksum_want:
            raise self._fail(
                S3Error(
                    String("BadDigest"),
                    String("The ") + self.check.checksum_header + " you specified did not match the calculated checksum.",
                )
            )


def read_whole[o: MutOrigin](mut body: RequestBody[o], cap: Int) raises S3Error -> List[UInt8]:
    """All of a body of at most `cap` bytes (an XML request document),
    checked as any body is. A longer body is 400 EntityTooLarge, refused
    from its Content-Length before a byte is read."""
    if body.check.length > cap:
        raise S3Error(String("EntityTooLarge"), String("Your request body is larger than this server accepts: ") + String(cap) + " bytes.")
    # One byte more than the body, so the read that finds its end has room.
    var out = List[UInt8](length=body.check.length + 1, fill=UInt8(0))
    var got = 0
    while True:
        var n: Int
        try:
            n = body.read_chunk(Span(out)[got:])
        except:
            if body.failure:
                raise body.failure.value().copy()
            raise S3Error.internal()
        if n == 0:
            break
        got += n
    out.resize(got, UInt8(0))
    return out^


def drain(mut reader: RequestBodyReader, limit: Int):
    """Read and drop up to `limit` bytes of a body the server answers
    without reading, so the answer is not lost to a reset of a connection
    with unread bytes; a longer body is left for http_server to close
    the connection on."""
    var scratch = List[UInt8](length=min(max(limit, 1), 65536), fill=UInt8(0))
    var seen = 0
    while seen < limit:
        try:
            var n = reader.read(Span(scratch))
            if n == 0:
                return
            seen += n
        except:
            return
