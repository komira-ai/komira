# =============================================================================
# nfs3_server/xdr.mojo — XDR (RFC 4506): the integers and the opaque data of
# the calls and replies, big-endian and padded to four bytes.
# =============================================================================
#
# The package keeps XDR to itself: nothing here is exported, and only the
# three RPC programs of the package read and write it. A reader is a
# position over bytes the caller holds (`_Cursor`), so nothing is copied and
# no span is stored. Every read checks that its bytes are there and refuses
# a short call, or opaque data longer than the protocol allows, as
# `_Garbage`: the call is answered GARBAGE_ARGS (rpc.mojo), or, for the call
# header itself, the connection ends.
#
# The writers append to the reply. A count or a length that is written
# before what it counts is known (READ, READDIR) is reserved with
# `_put_u32(out, 0)` and filled in with `_set_u32`.
# =============================================================================


struct _Garbage(Copyable, Movable):
    """Bytes that do not decode as what they must be: fewer than a field
    needs, or opaque data over its limit. `message` says what was being
    read, for a debugger; the reply carries no text."""

    var message: String

    def __init__(out self, var message: String):
        self.message = message^


struct _Cursor(Movable):
    """A position in bytes the caller holds, moved forward by each read."""

    var at: Int

    def __init__(out self, at: Int = 0):
        self.at = at

    def _need(self, bytes: Span[UInt8, _], count: Int, what: StaticString) raises _Garbage:
        if len(bytes) - self.at < count:
            raise _Garbage(
                String(what)
                + " needs "
                + String(count)
                + " bytes at "
                + String(self.at)
                + "; the call has "
                + String(len(bytes))
            )

    def u32(mut self, bytes: Span[UInt8, _], what: StaticString) raises _Garbage -> UInt32:
        """An unsigned integer: four bytes, most significant first."""
        self._need(bytes, 4, what)
        var value = _get_u32(bytes, self.at)
        self.at += 4
        return value

    def u64(mut self, bytes: Span[UInt8, _], what: StaticString) raises _Garbage -> UInt64:
        """An unsigned hyper integer: eight bytes, most significant first."""
        var high = self.u32(bytes, what)
        var low = self.u32(bytes, what)
        return (UInt64(high) << 32) | UInt64(low)

    def fixed(mut self, bytes: Span[UInt8, _], count: Int, what: StaticString) raises _Garbage -> Int:
        """Fixed-length opaque data of `count` bytes (a multiple of four in
        every use here): the offset where it starts."""
        self._need(bytes, count, what)
        var start = self.at
        self.at += count
        return start

    def opaque(
        mut self, bytes: Span[UInt8, _], limit: Int, what: StaticString
    ) raises _Garbage -> Tuple[Int, Int]:
        """Variable-length opaque data of at most `limit` bytes: the offset
        where its bytes start and their length. The padding after them is
        skipped, and it must be there."""
        var length = Int(self.u32(bytes, what))
        if length > limit:
            raise _Garbage(
                String(what)
                + " is "
                + String(length)
                + " bytes; at most "
                + String(limit)
                + " are allowed"
            )
        var padded = (length + 3) // 4 * 4
        self._need(bytes, padded, what)
        var start = self.at
        self.at += padded
        return (start, length)


def _get_u32(bytes: Span[UInt8, _], at: Int) -> UInt32:
    return (
        (UInt32(bytes[at]) << 24)
        | (UInt32(bytes[at + 1]) << 16)
        | (UInt32(bytes[at + 2]) << 8)
        | UInt32(bytes[at + 3])
    )


def _put_u32(mut out: List[UInt8], value: UInt32):
    out.append(UInt8((value >> 24) & 0xFF))
    out.append(UInt8((value >> 16) & 0xFF))
    out.append(UInt8((value >> 8) & 0xFF))
    out.append(UInt8(value & 0xFF))


def _put_u64(mut out: List[UInt8], value: UInt64):
    _put_u32(out, UInt32(value >> 32))
    _put_u32(out, UInt32(value & 0xFFFF_FFFF))


def _put_bool(mut out: List[UInt8], value: Bool):
    if value:
        _put_u32(out, 1)
    else:
        _put_u32(out, 0)


def _set_u32(mut out: List[UInt8], at: Int, value: UInt32):
    """Writes `value` over the four bytes at `at`, reserved before."""
    out[at] = UInt8((value >> 24) & 0xFF)
    out[at + 1] = UInt8((value >> 16) & 0xFF)
    out[at + 2] = UInt8((value >> 8) & 0xFF)
    out[at + 3] = UInt8(value & 0xFF)


def _put_opaque(mut out: List[UInt8], bytes: Span[UInt8, _]):
    """Variable-length opaque data: its length, the bytes, zero padding."""
    _put_u32(out, UInt32(len(bytes)))
    for i in range(len(bytes)):
        out.append(bytes[i])
    _put_pad(out, len(bytes))


def _put_pad(mut out: List[UInt8], length: Int):
    """The zeros that bring `length` bytes of opaque data to a multiple of
    four."""
    for _ in range((4 - length % 4) % 4):
        out.append(0)
