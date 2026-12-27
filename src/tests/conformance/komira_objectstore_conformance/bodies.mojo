# =============================================================================
# komira_objectstore_conformance/bodies.mojo -- the bytes the cases write,
#   the body a streamed write reads them from, and the sink a streamed read
#   puts them in.
# =============================================================================

from objectstore.refined_store import ChunkSink, ChunkSource


def body(seed: Int, length: Int) -> List[UInt8]:
    """`length` bytes of a pattern of its own for each `seed` (0..255): two
    seeds differ in the first byte, and the pattern repeats only every 251
    bytes."""
    var out = List[UInt8](capacity=length)
    for i in range(length):
        out.append(UInt8(((i % 251) * 31 + seed * 97) % 256))
    return out^


def slice_of(bytes: List[UInt8], start: Int, end: Int) -> List[UInt8]:
    """The bytes `[start, end)` of `bytes`."""
    var out = List[UInt8](capacity=end - start)
    for i in range(start, end):
        out.append(bytes[i])
    return out^


def same_bytes(a: List[UInt8], b: List[UInt8]) -> Bool:
    """True iff `a` and `b` hold the same bytes."""
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def bytes_got(want: List[UInt8], got: List[UInt8]) -> String:
    """What a read gave, for a violation: its length, and the offset of its
    first byte that is not `want`'s (a read that is only shorter or longer
    names no offset)."""
    var text = String(len(got)) + " bytes"
    for i in range(min(len(want), len(got))):
        if want[i] != got[i]:
            return text + ", the first wrong one at offset " + String(i)
    return text^


comptime BODY_FAILURE = "the conformance suite's body failed after "
"""The text a failing `PieceSource` raises, before the count of the bytes it
gave."""


struct PieceSource(ChunkSource, Movable, Deinitable):
    """A body of `data`, given at most `piece` bytes per read.

    With `fail_after` at or above 0, the read that comes once that many bytes
    were given raises `BODY_FAILURE` and the count (`failure()`), in place of
    the rest of the body or of its end. With `overclaim`, every read says it
    wrote one byte more than the span holds: a broken source."""

    var data: List[UInt8]
    var at: Int
    var piece: Int
    var fail_after: Int
    var overclaim: Bool

    def __init__(out self, var data: List[UInt8], piece: Int):
        """A body that gives all of `data` and ends."""
        self.data = data^
        self.at = 0
        self.piece = piece
        self.fail_after = -1
        self.overclaim = False

    @staticmethod
    def failing(var data: List[UInt8], piece: Int, fail_after: Int) -> PieceSource:
        """A body that gives `fail_after` bytes of `data` and then fails."""
        var s = PieceSource(data^, piece)
        s.fail_after = fail_after
        return s^

    @staticmethod
    def overclaiming(var data: List[UInt8], piece: Int) -> PieceSource:
        """A body that says each read wrote more than the span holds."""
        var s = PieceSource(data^, piece)
        s.overclaim = True
        return s^

    def failure(self) -> String:
        """The text this body raises when it fails."""
        return String(BODY_FAILURE) + String(self.fail_after) + " bytes"

    def read_chunk[o: Origin[mut=True]](mut self, dst: Span[UInt8, o]) raises -> Int:
        if self.overclaim:
            return len(dst) + 1
        if self.fail_after >= 0 and self.at >= self.fail_after:
            raise Error(self.failure())
        var n = min(self.piece, min(len(dst), len(self.data) - self.at))
        if self.fail_after >= 0:
            n = min(n, self.fail_after - self.at)
        for i in range(n):
            dst[i] = self.data[self.at + i]
        self.at += n
        return n


struct Collect(ChunkSink, Movable, Deinitable):
    """Keeps every chunk a streamed read gives, and the largest chunk."""

    var bytes: List[UInt8]
    var chunks: Int
    var largest: Int

    def __init__(out self):
        self.bytes = List[UInt8]()
        self.chunks = 0
        self.largest = 0

    def take_chunk[o: Origin](mut self, chunk: Span[UInt8, o]) raises:
        self.chunks += 1
        self.largest = max(self.largest, len(chunk))
        self.bytes.extend(chunk)
