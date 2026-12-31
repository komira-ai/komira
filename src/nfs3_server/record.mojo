# =============================================================================
# nfs3_server/record.mojo — record marking (RFC 5531, section 11): the
# records of RPC messages on a TCP stream.
# =============================================================================
#
# A record is one or more fragments, each a four-byte header and its bytes.
# The header's top bit marks the record's last fragment; the other 31 bits
# are the fragment's length. `RecordReader` takes the bytes of a connection
# as they come, in pieces of any size (a header may be split across reads),
# joins the fragments of a record, and holds it until the caller has
# answered it (`next`). It holds at most `max_record_bytes` of a record: a
# fragment that would take a record past that is refused (`RecordError`)
# before any of its bytes are kept, so a connection's memory is bounded by
# the configuration, not by what a client sends.
#
# A reply is sent as one fragment: `_put_record_mark` writes its header.
# =============================================================================

from nfs3_server.error import RecordError
from nfs3_server.xdr import _set_u32

comptime _LAST_FRAGMENT: UInt32 = 0x8000_0000
comptime _LENGTH_BITS: UInt32 = 0x7FFF_FFFF


struct RecordReader(Movable):
    """The record being read from a connection, at most `max_record_bytes`
    bytes."""

    var _record: List[UInt8]
    var _max: Int
    var _header: UInt32
    var _header_bytes: Int
    var _left: Int
    var _last: Bool
    var _ready: Bool
    var _in_record: Bool

    def __init__(out self, max_record_bytes: Int):
        self._record = List[UInt8]()
        self._max = max(max_record_bytes, 0)
        self._header = 0
        self._header_bytes = 0
        self._left = 0
        self._last = False
        self._ready = False
        self._in_record = False

    def push(mut self, data: Span[UInt8, _]) raises RecordError -> Int:
        """Takes the bytes of `data` until a record is whole, and returns how
        many it took: all of them, or those up to the end of the record. It
        takes none while a whole record waits for `next`. Raises when a
        fragment would make the record longer than `max_record_bytes`."""
        var used = 0
        while used < len(data) and not self._ready:
            if self._header_bytes < 4:
                self._header = (self._header << 8) | UInt32(data[used])
                self._in_record = True
                self._header_bytes += 1
                used += 1
                if self._header_bytes == 4:
                    self._start_fragment()
                continue
            var take = min(self._left, len(data) - used)
            for i in range(take):
                self._record.append(data[used + i])
            used += take
            self._left -= take
            if self._left == 0:
                self._end_fragment()
        return used

    def _start_fragment(mut self) raises RecordError:
        self._last = (self._header & _LAST_FRAGMENT) != 0
        self._left = Int(self._header & _LENGTH_BITS)
        if len(self._record) + self._left > self._max:
            raise RecordError(
                "a record of more than "
                + String(self._max)
                + " bytes: a fragment of "
                + String(self._left)
                + " bytes after "
                + String(len(self._record))
            )
        if self._left == 0:
            self._end_fragment()

    def _end_fragment(mut self):
        self._header = 0
        self._header_bytes = 0
        if self._last:
            self._ready = True

    def ready(self) -> Bool:
        """Whether a whole record waits to be answered."""
        return self._ready

    def record(self) -> Span[UInt8, type_of(Span(self._record)).origin]:
        """The bytes of the whole record, its fragments joined."""
        return Span[UInt8](self._record)

    def next(mut self):
        """Lets go of the whole record, so the next one can be read."""
        self._record.resize(0, 0)
        self._ready = False
        self._in_record = False

    def started(self) -> Bool:
        """Whether some bytes of a record that is not whole have been read:
        a connection that ends now ends inside a record."""
        if self._ready:
            return False
        return self._in_record


def _put_record_mark(mut out: List[UInt8], at: Int):
    """Writes over the four bytes reserved at `at` the header of a reply that
    is one fragment: the last-fragment bit and the length of the bytes after
    them."""
    _set_u32(out, at, _LAST_FRAGMENT | UInt32(len(out) - at - 4))
