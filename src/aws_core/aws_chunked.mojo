# =============================================================================
# aws_core/aws_chunked.mojo -- the aws-chunked framing of a request body
# =============================================================================
#
# The three streaming payload types of S3, decoded as the pieces of the body
# arrive:
#
#   STREAMING-AWS4-HMAC-SHA256-PAYLOAD          signed chunks
#   STREAMING-AWS4-HMAC-SHA256-PAYLOAD-TRAILER  signed chunks, signed trailer
#   STREAMING-UNSIGNED-PAYLOAD-TRAILER          plain chunks, a trailer
#
# The body is a run of chunks, `<size in hex>[;chunk-signature=<hex>]\r\n
# <data>\r\n`, ended by a chunk of size 0, then the trailer (`<name>:<value>`
# lines, and for a signed stream `x-amz-trailer-signature:<hex>`), then an
# empty line. In a signed stream each chunk's signature covers the one before
# it, from the signature of the request's head (sigv4_verify.mojo's
# SigV4ChunkChain), so a chunk can be neither changed nor moved; the trailer
# is signed in the same chain.
#
# Bounded by construction: the decoder holds one line, of at most the
# `max_line_bytes` it is made with, and the hash state of the chunk it is in.
# It holds none of the data: `next_data` hands back each run of data as a
# span of the piece it was given. That data is handed back as it arrives,
# before the signature of its chunk, which comes first but covers the whole
# chunk, is checked: a body whose decoding ends in a refusal is to be thrown
# away whole, as one whose checksum, known only at its end, fails.
# =============================================================================

from std.builtin.swap import swap

from crypto import Sha256

from .sigv4 import Header, _ascii_lower, _from_bytes, _hex_value, _trim_collapse
from .sigv4_verify import AwsRefusal, SigV4ChunkChain


comptime AWS_CHUNKED_SIGNED: StaticString = "STREAMING-AWS4-HMAC-SHA256-PAYLOAD"
comptime AWS_CHUNKED_SIGNED_TRAILER: StaticString = (
    "STREAMING-AWS4-HMAC-SHA256-PAYLOAD-TRAILER"
)
comptime AWS_CHUNKED_UNSIGNED_TRAILER: StaticString = (
    "STREAMING-UNSIGNED-PAYLOAD-TRAILER"
)

comptime _TRAILER_SIGNATURE = "x-amz-trailer-signature"
comptime _CHUNK_SIGNATURE = ";chunk-signature="

comptime _CR = UInt8(0x0D)
comptime _LF = UInt8(0x0A)

# Where the decoder is in the body.
comptime _HEADER = 0  # reading the line with the size of a chunk
comptime _DATA = 1  # in the data of a chunk
comptime _DATA_END = 2  # reading the CR LF after the data
comptime _TRAILER = 3  # reading the trailer's lines, up to the empty one
comptime _DONE = 4  # the empty line was read: only line ends may follow

# The most a chunk's size may be: what 15 hex digits hold.
comptime _MAX_CHUNK = 0x0FFFFFFFFFFFFFFF


def _refusal(code: StaticString, message: String) -> AwsRefusal:
    return AwsRefusal(String(code), message)


def _malformed(text: String) -> AwsRefusal:
    return _refusal(
        "InvalidRequest", "The aws-chunked body is malformed: " + text + "."
    )


def _mismatch() -> AwsRefusal:
    return _refusal(
        "SignatureDoesNotMatch",
        String(
            "The request signature does not match the one calculated from the"
            " request."
        ),
    )


def _is_trailable(name: String) -> Bool:
    """A checksum a trailer may carry."""
    return (
        name == "x-amz-checksum-crc32"
        or name == "x-amz-checksum-crc32c"
        or name == "x-amz-checksum-crc64nvme"
        or name == "x-amz-checksum-sha1"
        or name == "x-amz-checksum-sha256"
    )


def _header(headers: List[Header], name: String) -> Optional[String]:
    """The first header called `name` (lower case), trimmed."""
    for i in range(len(headers)):
        if _trim_collapse(_ascii_lower(headers[i].name)) == name:
            return _trim_collapse(headers[i].value)
    return None


def _decimal(text: String) -> Int:
    """The value of 1 to 18 decimal digits, or -1."""
    var b = text.as_bytes()
    if len(b) == 0 or len(b) > 18:
        return -1
    var v = 0
    for i in range(len(b)):
        if b[i] < UInt8(0x30) or b[i] > UInt8(0x39):
            return -1
        v = v * 10 + Int(b[i] - UInt8(0x30))
    return v


@fieldwise_init
struct AwsChunkedFraming(Copyable, Movable):
    """What the head of a request says of its aws-chunked body.

    `signed`: the chunks carry signatures. `trailer`: the checksum header the
    trailer carries (lower case), if the body has a trailer.
    `decoded_length`: x-amz-decoded-content-length, the length of the data,
    which is not the length of the body."""

    var signed: Bool
    var trailer: Optional[String]
    var decoded_length: Int


def aws_chunked_framing(
    headers: List[Header],
) raises AwsRefusal -> Optional[AwsChunkedFraming]:
    """The framing of a body whose x-amz-content-sha256 is one of the three
    streaming payload types; none for any other body.

    Refuses another `STREAMING-` type (`NotImplemented`), no
    x-amz-decoded-content-length (`MissingContentLength`), one that is not a
    whole number (`InvalidArgument`), and a body with a trailer whose
    x-amz-trailer does not name one checksum (`InvalidRequest`)."""
    var claim = _header(headers, String("x-amz-content-sha256"))
    if not claim:
        return None
    ref kind = claim.value()
    var signed: Bool
    var trailing: Bool
    if kind == AWS_CHUNKED_SIGNED:
        signed = True
        trailing = False
    elif kind == AWS_CHUNKED_SIGNED_TRAILER:
        signed = True
        trailing = True
    elif kind == AWS_CHUNKED_UNSIGNED_TRAILER:
        signed = False
        trailing = True
    elif kind.startswith("STREAMING-"):
        raise _refusal(
            "NotImplemented",
            "The payload type " + kind + " is not supported.",
        )
    else:
        return None
    var text = _header(headers, String("x-amz-decoded-content-length"))
    if not text:
        raise _refusal(
            "MissingContentLength",
            String("An aws-chunked body needs x-amz-decoded-content-length."),
        )
    var decoded = _decimal(text.value())
    if decoded < 0:
        raise _refusal(
            "InvalidArgument",
            String("x-amz-decoded-content-length is not a length."),
        )
    var trailer = Optional[String]()
    if trailing:
        var name = _header(headers, String("x-amz-trailer"))
        var lower = String("")
        if name:
            lower = _ascii_lower(name.value())
        if not _is_trailable(lower):
            raise _refusal(
                "InvalidRequest",
                String(
                    "x-amz-trailer must name one checksum"
                    " (x-amz-checksum-crc32, -crc32c, -crc64nvme, -sha1 or"
                    " -sha256) for a body with a trailer."
                ),
            )
        trailer = lower
    return AwsChunkedFraming(signed, trailer^, decoded)


def _text(b: Span[UInt8, _]) -> Optional[String]:
    """The bytes as text, if they are ASCII with no control byte but HT."""
    var out = List[UInt8](capacity=len(b))
    for i in range(len(b)):
        var c = b[i]
        if (c < UInt8(0x20) and c != UInt8(0x09)) or c >= UInt8(0x7F):
            return None
        out.append(c)
    return _from_bytes(out)


def _chunk_size(b: Span[UInt8, _]) -> Int:
    """The size of a chunk, in hex digits only, or -1."""
    if len(b) == 0:
        return -1
    var v = 0
    for i in range(len(b)):
        var d = _hex_value(b[i])
        if d < 0 or v > (_MAX_CHUNK >> 4):
            return -1
        v = v * 16 + d
    return v


def _signature(b: Span[UInt8, _]) raises AwsRefusal -> Array[UInt8, 32]:
    """The 32 bytes of 64 hex digits; anything else does not match."""
    if len(b) != 64:
        raise _mismatch()
    var out = Array[UInt8, 32](fill=0)
    for i in range(32):
        var hi = _hex_value(b[2 * i])
        var lo = _hex_value(b[2 * i + 1])
        if hi < 0 or lo < 0:
            raise _mismatch()
        out[i] = UInt8(hi * 16 + lo)
    return out^


struct AwsChunkedDecoder(Movable):
    """The decoder of one aws-chunked body.

    Feed it each piece of the body as it arrives:

        var at = 0
        while at < len(piece):
            var data = decoder.next_data(piece, at)
            # data: the next run of the object's bytes, a span of `piece`

    and call `finish()` after the last piece. A refusal ends the body: throw
    away whatever data it gave."""

    var _framing: AwsChunkedFraming
    var _chain: Optional[SigV4ChunkChain]
    var _max_line: Int
    var _phase: Int
    var _left: Int
    var _decoded: Int
    var _line: List[UInt8]
    var _hash: Sha256
    var _wanted: Array[UInt8, 32]
    var _value: Optional[String]
    var _canonical: String
    var _trailer_signature: Optional[Array[UInt8, 32]]

    def __init__(
        out self,
        framing: AwsChunkedFraming,
        var chain: Optional[SigV4ChunkChain],
        max_line_bytes: Int,
    ) raises AwsRefusal:
        """A decoder for a body with this framing, which holds a line of at
        most `max_line_bytes`. A signed stream needs `chain`, the chain of the
        request whose signature was checked (`SigV4Verified.chunk_chain()`):
        without one nothing can check it, so it is refused
        (`NotImplemented`). The chain of an unsigned stream is not used."""
        if framing.signed and not chain:
            raise _refusal(
                "NotImplemented",
                String(
                    "A signed aws-chunked body needs the chain of its"
                    " request's signature."
                ),
            )
        self._framing = framing.copy()
        if framing.signed:
            self._chain = chain^
        else:
            self._chain = None
        self._max_line = max_line_bytes
        self._phase = _HEADER
        self._left = 0
        self._decoded = 0
        self._line = List[UInt8]()
        self._hash = Sha256()
        self._wanted = Array[UInt8, 32](fill=0)
        self._value = None
        self._canonical = String("")
        self._trailer_signature = None

    def next_data[
        origin: Origin[mut=False]
    ](
        mut self, piece: Span[UInt8, origin], mut at: Int
    ) raises AwsRefusal -> Span[UInt8, origin]:
        """Reads `piece` from `at` on, and gives the next run of data in it
        (empty when the rest of the piece held none), moving `at` past what
        was read. Call it until `at` is `len(piece)`.

        Refuses (`InvalidRequest`) a body not framed as it must be, a line
        over `max_line_bytes`, and bytes after the end;
        (`SignatureDoesNotMatch`) a chunk or a trailer whose signature is not
        the one the chain gives; (`IncompleteBody`) more data than
        x-amz-decoded-content-length."""
        var n = len(piece)
        while at < n:
            if self._phase == _DATA:
                var take = min(n - at, self._left)
                var data = piece[at : at + take]
                at += take
                self._take_data(data)
                return data
            if self._phase == _DONE:
                # Line ends may follow the empty line (minio-go sends one
                # more CR LF); nothing else.
                while at < n:
                    if piece[at] != _CR and piece[at] != _LF:
                        raise _malformed(
                            String("bytes follow the end of the trailer")
                        )
                    at += 1
                break
            var end = at
            while end < n and piece[end] != _LF:
                end += 1
            var found = end < n
            if found:
                end += 1
            if len(self._line) + (end - at) > self._max_line:
                raise _malformed(
                    String("a line is longer than the decoder's limit")
                )
            for i in range(at, end):
                self._line.append(piece[i])
            at = end
            if found:
                # The line is swapped out while it is read, so that reading
                # it may change the decoder; its buffer comes back after.
                var line = List[UInt8]()
                swap(line, self._line)
                self._read_line(Span[UInt8](line))
                line.clear()
                swap(line, self._line)
        return piece[at:at]

    def _take_data(mut self, data: Span[UInt8, _]) raises AwsRefusal:
        self._decoded += len(data)
        if self._decoded > self._framing.decoded_length:
            raise _refusal(
                "IncompleteBody",
                String(
                    "The body has more data than x-amz-decoded-content-length"
                    " says."
                ),
            )
        self._left -= len(data)
        if self._chain:
            self._hash.update(data)
        if self._left == 0:
            self._phase = _DATA_END
            if self._chain:
                self._check_chunk()

    def _check_chunk(mut self) raises AwsRefusal:
        var digest = Array[UInt8, 32](fill=0)
        self._hash.finalize_into(digest)
        self._hash.reset()
        if not self._chain.value().verify_chunk(digest, self._wanted):
            raise _mismatch()

    def _read_line(mut self, line: Span[UInt8, _]) raises AwsRefusal:
        var n = len(line)
        if self._phase == _HEADER:
            if n < 2 or line[n - 2] != _CR:
                raise _malformed(String("a line is not ended by CR LF"))
            self._read_header(line[0 : n - 2])
        elif self._phase == _DATA_END:
            if n != 2 or line[0] != _CR:
                raise _malformed(String("a chunk is not followed by CR LF"))
            self._phase = _HEADER
        else:
            # A trailer line ends with LF, CR LF most often: minio-go (so
            # mc) ends the checksum line of an unsigned trailer with LF
            # alone, and S3 takes it.
            var m = n - 1
            if m > 0 and line[m - 1] == _CR:
                m -= 1
            var text = _text(line[0:m])
            if not text:
                raise _malformed(String("a line of the trailer is not text"))
            self._read_trailer(text.value())

    def _read_header(mut self, b: Span[UInt8, _]) raises AwsRefusal:
        var size_end = len(b)
        if self._chain:
            var mark_text = String(_CHUNK_SIGNATURE)
            var mark = mark_text.as_bytes()
            var at = -1
            for i in range(len(b) - len(mark) + 1):
                var same = True
                for j in range(len(mark)):
                    if b[i + j] != mark[j]:
                        same = False
                        break
                if same:
                    at = i
                    break
            if at < 0:
                raise _malformed(String("a chunk has no chunk-signature"))
            size_end = at
            self._wanted = _signature(b[at + len(mark) : len(b)])
        var size = _chunk_size(b[0:size_end])
        if size < 0:
            raise _malformed(String("the size of a chunk is not a number"))
        if size == 0:
            self._phase = _TRAILER
            if self._chain:
                self._check_chunk()
        else:
            self._phase = _DATA
            self._left = size

    def _read_trailer(mut self, text: String) raises AwsRefusal:
        if text.byte_length() == 0:
            self._end_trailer()
            return
        var colon = text.find(":").or_else(-1)
        var name: String
        var value: String
        var tb = text.as_bytes()
        if colon < 0:
            name = text
            value = String("")
        else:
            name = _from_bytes_span(tb[0:colon])
            value = _from_bytes_span(tb[colon + 1 : len(tb)])
        name = _ascii_lower(_trim_collapse(name))
        value = _trim_collapse(value)
        var has_trailer = Bool(self._framing.trailer)
        var announced = False
        if has_trailer and not self._value:
            announced = self._framing.trailer.value() == name
        var signs = (
            has_trailer
            and Bool(self._chain)
            and not self._trailer_signature
        )
        if announced:
            self._canonical = name + ":" + value + "\n"
            self._value = value
        elif signs and name == _TRAILER_SIGNATURE:
            self._trailer_signature = _signature(value.as_bytes())
        else:
            raise _malformed(
                String(
                    "a line of the trailer is not the one x-amz-trailer"
                    " announced"
                )
            )

    def _end_trailer(mut self) raises AwsRefusal:
        self._phase = _DONE
        if not self._framing.trailer:
            return
        if not self._value:
            raise _refusal(
                "InvalidRequest",
                "The trailer "
                + self._framing.trailer.value()
                + " that x-amz-trailer announced is not in the body.",
            )
        if self._chain:
            if not self._trailer_signature:
                raise _mismatch()
            if not self._chain.value().verify_trailer(
                self._canonical, self._trailer_signature.value()
            ):
                raise _mismatch()

    def finish(mut self) raises AwsRefusal -> Optional[String]:
        """The end of the body: the value of the trailing checksum, if the
        body has a trailer.

        Refuses (`IncompleteBody`) a body that ended before its last chunk
        and trailer, or whose data is not x-amz-decoded-content-length
        long."""
        if self._phase != _DONE:
            raise _refusal(
                "IncompleteBody",
                String(
                    "The aws-chunked body ended before its last chunk and"
                    " trailer."
                ),
            )
        if self._decoded != self._framing.decoded_length:
            raise _refusal(
                "IncompleteBody",
                "The body decoded to "
                + String(self._decoded)
                + " bytes, and x-amz-decoded-content-length says "
                + String(self._framing.decoded_length)
                + ".",
            )
        return self._value.copy()


def _from_bytes_span(b: Span[UInt8, _]) -> String:
    var out = List[UInt8](capacity=len(b))
    for i in range(len(b)):
        out.append(b[i])
    return _from_bytes(out)
