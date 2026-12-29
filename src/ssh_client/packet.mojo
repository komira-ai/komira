# =============================================================================
# ssh_client/packet.mojo — the binary packet of RFC 4253 section 6, in clear
# before the first NEWKEYS and under AES-256-GCM after it.
# =============================================================================
#
# A packet is `uint32 packet_length`, `byte padding_length`, the payload, and
# at least 4 bytes of padding. In clear the whole packet is a multiple of 8
# bytes. Under AES-256-GCM (RFC 5647 section 7, as OpenSSH's
# `aes256-gcm` at `openssh.com` does it) the length is not encrypted but is the
# additional data, everything after it is a multiple of 16 bytes and is
# encrypted, and the 16-byte tag follows; the nonce is the 4 fixed bytes of
# the derived IV and an 8-byte big-endian counter that starts at the IV's
# last 8 bytes and adds one per packet. No MAC is sent: the tag is the MAC.
#
# The client pads with the fewest bytes that keep these rules, and the bytes
# are zeros. RFC 4253 asks for random padding; here the padding is encrypted
# and authenticated under a nonce used once, so its bytes say nothing, and
# zeros make the client's packets a function of what it is given (the tests
# replay captured sessions byte for byte).
#
# AES-256-GCM is `crypto`'s, over aws-lc.
# =============================================================================

from crypto import AesGcm256

from ssh_client.error import SshClientError, SshClientRefusal
from ssh_client.wire import _put_u32

comptime MAX_PACKET = 35000
"""The largest `packet_length` the client reads, the size RFC 4253 section
6.1 says every implementation handles. A server packet longer than this is
refused, so the bytes the client holds of one packet are bounded."""

comptime _TAG = 16
comptime _MIN_PADDING = 4


def _padding(unpadded: Int, block: Int) -> Int:
    """The fewest padding bytes, at least 4, that make `unpadded` plus them a
    multiple of `block`."""
    var padding = block - (unpadded % block)
    if padding < _MIN_PADDING:
        padding += block
    return padding


def _plain_packet(payload: Span[UInt8, _]) -> List[UInt8]:
    """`payload` as a packet in clear: the length, the padding length, the
    payload and zero padding, a multiple of 8 bytes in all."""
    var padding = _padding(5 + len(payload), 8)
    var out = List[UInt8](capacity=5 + len(payload) + padding)
    _put_u32(out, UInt32(1 + len(payload) + padding))
    out.append(UInt8(padding))
    for b in payload:
        out.append(b)
    for _ in range(padding):
        out.append(0)
    return out^


def _bad_packet(message: String) -> SshClientError:
    return SshClientError(SshClientRefusal.BAD_PACKET, message.copy())


def _read_length(buffered: Span[UInt8, _]) -> Int:
    """The `packet_length` at the start of `buffered` (at least 4 bytes)."""
    return (
        (Int(buffered[0]) << 24)
        | (Int(buffered[1]) << 16)
        | (Int(buffered[2]) << 8)
        | Int(buffered[3])
    )


def _check_length(length: Int, block: Int) raises SshClientError:
    """Refuses a `packet_length` above `MAX_PACKET`, or one that cannot hold
    the padding length, a message number and 4 bytes of padding, or that
    breaks the alignment of `block` (in clear the 4 length bytes count)."""
    if length > MAX_PACKET:
        raise _bad_packet("a packet longer than the client reads")
    if length < 6:
        raise _bad_packet("a packet too short to hold a message")
    var aligned = length if block == 16 else length + 4
    if aligned % block != 0:
        raise _bad_packet("a packet that is not a whole number of blocks")


def _payload_of(body: Span[UInt8, _]) raises SshClientError -> List[UInt8]:
    """The payload of a packet's `body` (the padding length, the payload and
    the padding): refused when the padding is under 4 bytes or leaves no
    message number."""
    var padding = Int(body[0])
    if padding < _MIN_PADDING or padding > len(body) - 2:
        raise _bad_packet("a packet whose padding length is out of range")
    var out = List[UInt8](capacity=len(body) - 1 - padding)
    for i in range(1, len(body) - padding):
        out.append(body[i])
    return out^


struct _GcmDirection(Movable):
    """AES-256-GCM in one direction: the cipher keyed once, the fixed part of
    the nonce and the invocation counter."""

    var _cipher: AesGcm256
    var _fixed: Array[UInt8, 4]
    var _counter: UInt64

    def __init__(out self, key: Array[UInt8, 32], iv: Array[UInt8, 12]):
        self._cipher = AesGcm256(key)
        self._fixed = Array[UInt8, 4](fill=UInt8(0))
        var counter = UInt64(0)
        for i in range(4):
            self._fixed[i] = iv[i]
        for i in range(4, 12):
            counter = (counter << 8) | UInt64(iv[i])
        self._counter = counter

    def _next_nonce(mut self) -> Array[UInt8, 12]:
        """The nonce of the next packet; the counter then adds one, wrapping
        at 2**64 as OpenSSH's does."""
        var nonce = Array[UInt8, 12](fill=UInt8(0))
        for i in range(4):
            nonce[i] = self._fixed[i]
        for i in range(8):
            nonce[4 + i] = UInt8((self._counter >> UInt64(56 - 8 * i)) & 0xFF)
        self._counter = self._counter + 1
        return nonce^

    def seal(mut self, payload: Span[UInt8, _]) raises SshClientError -> List[UInt8]:
        """`payload` as an encrypted packet: the length in clear, then the
        padding length, the payload and zero padding encrypted, then the
        tag."""
        var padding = _padding(1 + len(payload), 16)
        var body_length = 1 + len(payload) + padding
        var length = List[UInt8](capacity=4)
        _put_u32(length, UInt32(body_length))
        var body = List[UInt8](capacity=body_length + _TAG)
        body.append(UInt8(padding))
        for b in payload:
            body.append(b)
        for _ in range(padding + _TAG):
            body.append(0)
        _seal(self._cipher, self._next_nonce(), Span[UInt8](length), Span[UInt8](body))
        var out = List[UInt8](capacity=4 + len(body))
        for b in length:
            out.append(b)
        for b in body:
            out.append(b)
        return out^

    def open(
        mut self, length: Span[UInt8, _], var sealed: List[UInt8]
    ) raises SshClientError -> List[UInt8]:
        """The payload of the packet whose clear `length` bytes are `length`
        and whose encrypted body and tag are `sealed`. Raises `BAD_TAG` when
        the tag does not verify."""
        var nonce = self._next_nonce()
        try:
            self._cipher.open_in_place(nonce, length, Span[UInt8](sealed))
        except:
            raise SshClientError(
                SshClientRefusal.BAD_TAG,
                "a packet whose AES-256-GCM tag does not verify",
            )
        return _payload_of(Span(sealed)[0 : len(sealed) - _TAG])


def _seal[
    o: Origin[mut=True]
](
    mut cipher: AesGcm256,
    nonce: Array[UInt8, 12],
    aad: Span[UInt8, _],
    plaintext_then_tag: Span[UInt8, o],
) raises SshClientError:
    """`crypto`'s AES-256-GCM seal in place. Raises `BAD_TAG` when `crypto`
    refuses (a buffer shorter than the tag, or a failure of aws-lc)."""
    try:
        cipher.seal_in_place(nonce, aad, plaintext_then_tag)
    except:
        raise SshClientError(
            SshClientRefusal.BAD_TAG, "the AES-256-GCM sealer failed"
        )
