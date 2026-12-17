# =============================================================================
# ssh_client/wire.mojo — the SSH wire values of RFC 4251 section 5 and the
# message numbers of RFC 4250 section 4.1 that the client sends or reads.
# =============================================================================
#
# A `byte`, a `boolean`, a big-endian `uint32` and a `string` (a `uint32`
# length and that many bytes); an `mpint` only as the client writes the
# shared secret. `_Reader` reads them from a copy of a payload and raises
# `BAD_PACKET` when a value runs past the end. The writers append to a
# `List[UInt8]`. Nothing here is cryptography.
# =============================================================================

from ssh_client.error import SshClientError, SshClientRefusal

# The message numbers (RFC 4250 section 4.1.2).
comptime _MSG_DISCONNECT: UInt8 = 1
comptime _MSG_IGNORE: UInt8 = 2
comptime _MSG_UNIMPLEMENTED: UInt8 = 3
comptime _MSG_DEBUG: UInt8 = 4
comptime _MSG_SERVICE_REQUEST: UInt8 = 5
comptime _MSG_SERVICE_ACCEPT: UInt8 = 6
comptime _MSG_KEXINIT: UInt8 = 20
comptime _MSG_NEWKEYS: UInt8 = 21
comptime _MSG_KEX_ECDH_INIT: UInt8 = 30
comptime _MSG_KEX_ECDH_REPLY: UInt8 = 31
comptime _MSG_USERAUTH_REQUEST: UInt8 = 50
comptime _MSG_USERAUTH_FAILURE: UInt8 = 51
comptime _MSG_USERAUTH_SUCCESS: UInt8 = 52
comptime _MSG_USERAUTH_BANNER: UInt8 = 53
comptime _MSG_GLOBAL_REQUEST: UInt8 = 80
comptime _MSG_REQUEST_FAILURE: UInt8 = 82
comptime _MSG_CHANNEL_OPEN: UInt8 = 90
comptime _MSG_CHANNEL_OPEN_CONFIRMATION: UInt8 = 91
comptime _MSG_CHANNEL_OPEN_FAILURE: UInt8 = 92
comptime _MSG_CHANNEL_WINDOW_ADJUST: UInt8 = 93
comptime _MSG_CHANNEL_DATA: UInt8 = 94
comptime _MSG_CHANNEL_EXTENDED_DATA: UInt8 = 95
comptime _MSG_CHANNEL_EOF: UInt8 = 96
comptime _MSG_CHANNEL_CLOSE: UInt8 = 97
comptime _MSG_CHANNEL_REQUEST: UInt8 = 98
comptime _MSG_CHANNEL_SUCCESS: UInt8 = 99
comptime _MSG_CHANNEL_FAILURE: UInt8 = 100

comptime _TRUNCATED = "a message that ends inside a field"


def _bad_packet(message: String) -> SshClientError:
    return SshClientError(SshClientRefusal.BAD_PACKET, message.copy())


struct _Reader(Movable):
    """Reads SSH wire values from the start of `data`, in order."""

    var _data: List[UInt8]
    var _at: Int

    def __init__(out self, var data: List[UInt8]):
        self._data = data^
        self._at = 0

    def done(self) -> Bool:
        """Whether every byte has been read."""
        return self._at == len(self._data)

    def bytes(mut self, n: Int) raises SshClientError -> List[UInt8]:
        if n > len(self._data) - self._at:
            raise _bad_packet(_TRUNCATED)
        var out = List[UInt8](capacity=n)
        for i in range(self._at, self._at + n):
            out.append(self._data[i])
        self._at += n
        return out^

    def byte(mut self) raises SshClientError -> UInt8:
        if self._at >= len(self._data):
            raise _bad_packet(_TRUNCATED)
        var b = self._data[self._at]
        self._at += 1
        return b

    def boolean(mut self) raises SshClientError -> Bool:
        return self.byte() != 0

    def u32(mut self) raises SshClientError -> UInt32:
        var b = self.bytes(4)
        return (
            (UInt32(b[0]) << 24)
            | (UInt32(b[1]) << 16)
            | (UInt32(b[2]) << 8)
            | UInt32(b[3])
        )

    def string(mut self) raises SshClientError -> List[UInt8]:
        var n = Int(self.u32())
        return self.bytes(n)


def _list_of[n: Int](array: Array[UInt8, n]) -> List[UInt8]:
    """The bytes of `array` as a list."""
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(array[i])
    return out^


def _put_byte(mut out: List[UInt8], b: UInt8):
    out.append(b)


def _put_bool(mut out: List[UInt8], value: Bool):
    out.append(UInt8(1) if value else UInt8(0))


def _put_u32(mut out: List[UInt8], n: UInt32):
    out.append(UInt8((n >> 24) & 0xFF))
    out.append(UInt8((n >> 16) & 0xFF))
    out.append(UInt8((n >> 8) & 0xFF))
    out.append(UInt8(n & 0xFF))


def _put_bytes(mut out: List[UInt8], bytes: Span[UInt8, _]):
    for b in bytes:
        out.append(b)


def _put_string(mut out: List[UInt8], bytes: Span[UInt8, _]):
    """Appends `bytes` as an SSH string. Every string the client writes is far
    below 4 GiB: the longest is a channel data string, at most
    `MAX_DATA` bytes."""
    _put_u32(out, UInt32(len(bytes)))
    _put_bytes(out, bytes)


def _put_text(mut out: List[UInt8], text: String):
    _put_string(out, text.as_bytes())


def _put_mpint(mut out: List[UInt8], magnitude: Span[UInt8, _]):
    """Appends the non-negative integer whose big-endian bytes are
    `magnitude` as an `mpint`: no leading zero byte, and one zero byte put in
    front when the first byte has its high bit set (RFC 4251 section 5)."""
    var start = 0
    while start < len(magnitude) and magnitude[start] == 0:
        start += 1
    var n = len(magnitude) - start
    var lead = n > 0 and (magnitude[start] & 0x80) != 0
    _put_u32(out, UInt32(n + 1) if lead else UInt32(n))
    if lead:
        out.append(0)
    for i in range(start, len(magnitude)):
        out.append(magnitude[i])


def _equal(a: Span[UInt8, _], b: Span[UInt8, _]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def _is_text(bytes: Span[UInt8, _], text: String) -> Bool:
    return _equal(bytes, text.as_bytes())


def _has_name(name_list: Span[UInt8, _], name: String) -> Bool:
    """Whether the comma-separated `name-list` holds `name` as one of its
    names (RFC 4251 section 5)."""
    var want = name.as_bytes()
    var start = 0
    for i in range(len(name_list) + 1):
        if i == len(name_list) or name_list[i] == UInt8(ord(",")):
            if _equal(name_list[start:i], want):
                return True
            start = i + 1
    return False
