# =============================================================================
# ssh_keys/wire.mojo — the SSH wire values of RFC 4251 section 5 that keys and
# certificates are made of, and the line syntax around them.
# =============================================================================
#
# A `uint32` and a `uint64` are big-endian; a `string` is a `uint32` length
# and that many bytes. `_Reader` reads them from a copy of the bytes and
# raises `TRUNCATED`, with the message it was made with, when a value runs
# past the end. The writers append to a `List[UInt8]`. Nothing here is
# cryptography.
# =============================================================================

from encoding import base64_decode

from ssh_keys.error import SshKeyError, SshKeyRefusal


struct _Reader(Movable):
    """Reads SSH wire values from the start of `data`, in order."""

    var _data: List[UInt8]
    var _at: Int
    var _truncated: String

    def __init__(out self, var data: List[UInt8], truncated: String):
        """`truncated` is the message of the `TRUNCATED` error a read past the
        end raises."""
        self._data = data^
        self._at = 0
        self._truncated = truncated.copy()

    def position(self) -> Int:
        """How many bytes have been read."""
        return self._at

    def done(self) -> Bool:
        """Whether every byte has been read."""
        return self._at == len(self._data)

    def rest(self) -> List[UInt8]:
        """The bytes not read yet."""
        var out = List[UInt8](capacity=len(self._data) - self._at)
        for i in range(self._at, len(self._data)):
            out.append(self._data[i])
        return out^

    def head(self, n: Int) -> List[UInt8]:
        """The first `n` bytes, read or not (`n` at most the length)."""
        var out = List[UInt8](capacity=n)
        for i in range(n):
            out.append(self._data[i])
        return out^

    def bytes(mut self, n: Int) raises SshKeyError -> List[UInt8]:
        if n > len(self._data) - self._at:
            raise SshKeyError(SshKeyRefusal.TRUNCATED, self._truncated.copy())
        var out = List[UInt8](capacity=n)
        for i in range(self._at, self._at + n):
            out.append(self._data[i])
        self._at += n
        return out^

    def u32(mut self) raises SshKeyError -> UInt32:
        var b = self.bytes(4)
        return (
            (UInt32(b[0]) << 24)
            | (UInt32(b[1]) << 16)
            | (UInt32(b[2]) << 8)
            | UInt32(b[3])
        )

    def u64(mut self) raises SshKeyError -> UInt64:
        var high = UInt64(self.u32())
        var low = UInt64(self.u32())
        return (high << 32) | low

    def string(mut self) raises SshKeyError -> List[UInt8]:
        var n = Int(self.u32())
        return self.bytes(n)

    def wipe(mut self):
        """Overwrites the copy of the bytes with zeros (a secret's reader)."""
        for i in range(len(self._data)):
            self._data[i] = 0


def _list_of[n: Int](array: Array[UInt8, n]) -> List[UInt8]:
    """The bytes of `array` as a list."""
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(array[i])
    return out^


def _put_u32(mut out: List[UInt8], n: UInt32):
    out.append(UInt8((n >> 24) & 0xFF))
    out.append(UInt8((n >> 16) & 0xFF))
    out.append(UInt8((n >> 8) & 0xFF))
    out.append(UInt8(n & 0xFF))


def _put_u64(mut out: List[UInt8], n: UInt64):
    _put_u32(out, UInt32(n >> 32))
    _put_u32(out, UInt32(n & 0xFFFFFFFF))


def _put_string(mut out: List[UInt8], bytes: Span[UInt8, _]):
    """Appends `bytes` as an SSH string. Every string this package writes is
    far below 4 GiB: `sign_certificate` refuses a spec whose text is longer
    than `MAX_CERTIFICATE_LINE` before it writes one."""
    _put_u32(out, UInt32(len(bytes)))
    for b in bytes:
        out.append(b)


def _put_text(mut out: List[UInt8], text: String):
    _put_string(out, text.as_bytes())


def _equal(a: Span[UInt8, _], b: Span[UInt8, _]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def _is_text(bytes: Span[UInt8, _], text: String) -> Bool:
    return _equal(bytes, text.as_bytes())


def _less(a: Span[UInt8, _], b: Span[UInt8, _]) -> Bool:
    """Whether `a` sorts before `b` byte by byte, as C's `strcmp` orders the
    names OpenSSH checks."""
    var n = min(len(a), len(b))
    for i in range(n):
        if a[i] != b[i]:
            return a[i] < b[i]
    return len(a) < len(b)


def _utf8(
    bytes: List[UInt8], refusal: SshKeyRefusal, message: String
) raises SshKeyError -> String:
    """`bytes` as a String; refused with `message` when not UTF-8."""
    try:
        return String(from_utf8=Span(bytes))
    except:
        raise SshKeyError(refusal, message.copy())


def _base64(
    text: String, refusal: SshKeyRefusal, message: String
) raises SshKeyError -> List[UInt8]:
    """The bytes of padded base64 `text`; refused with `message` when it is
    not base64."""
    try:
        return base64_decode(text)
    except:
        raise SshKeyError(refusal, message.copy())


def _has_break(line: String) -> Bool:
    """Whether `line` holds a line feed, a carriage return or a NUL."""
    for b in line.as_bytes():
        if b == 0x0A or b == 0x0D or b == 0:
            return True
    return False


def _fields(line: String) -> List[String]:
    """The fields of `line` separated by runs of spaces and tabs, as `sshd`
    reads a line of `authorized_keys`. A field of a String cut only
    at those ASCII bytes is still UTF-8, so no field is checked again."""
    var out = List[String]()
    var field = List[UInt8]()
    for b in line.as_bytes():
        if b == 0x20 or b == 0x09:
            if len(field) > 0:
                out.append(String(unsafe_from_utf8=Span(field)))
                field = List[UInt8]()
        else:
            field.append(b)
    if len(field) > 0:
        out.append(String(unsafe_from_utf8=Span(field)))
    return out^
