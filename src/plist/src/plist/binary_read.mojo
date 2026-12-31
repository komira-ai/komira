# =============================================================================
# plist/binary_read.mojo — `read_plist_binary`: a `bplist00` list to its value.
# =============================================================================
#
# The layout (Apple's CFBinaryPList.c): the magic `bplist00`, the objects,
# the offset table, and a 32-byte trailer: 6 unused bytes, the size in bytes
# of an offset-table entry and of an object reference (each 1, 2, 3, 4 or 8),
# then three big-endian 64-bit numbers: the count of objects, the top
# object's index and the offset of the offset table. Entry `i` of the table is
# the byte offset of object `i`.
#
# The trailer and the offset table are checked before any object is read:
#
#   * a list too short to hold its magic and trailer, or an entry or
#     reference size other than 1, 2, 3, 4 or 8, is `BAD_TRAILER`;
#   * the table must end at or before the trailer, and every entry must
#     point between the magic and the table (bytes 8 up to the table's
#     offset): else `BAD_OFFSET_TABLE`, naming the entry. Rust's `plist`
#     crate checks only the entries it follows, and only against the
#     trailer; Apple's reader checks every entry against the table, so no
#     list Apple writes is refused here;
#   * the top object's index must name an entry (`BAD_REFERENCE`).
#
# The objects are then read from the top one, as the Rust crate reads them:
# booleans; integers of 1, 2 and 4 bytes (unsigned), 8 bytes (signed) and 16
# bytes (inside the 64-bit unsigned range, else `INTEGER_RANGE`); reals of 4
# and 8 bytes; dates (a double of seconds since 2001-01-01); data; strings,
# ASCII form as UTF-8 and Unicode form as UTF-16 big-endian (`BAD_STRING`
# when they are not); UIDs of 1 to 8 bytes; arrays and dictionaries of
# references. Any other marker (null, fill, set, an integer or real of
# another size) is `BAD_OBJECT`, and so is an object whose length runs into
# the trailer. A reference must name an entry (`BAD_REFERENCE`); a
# dictionary's keys must be strings (`BAD_STRUCTURE`).
#
# Bounded by construction:
#
#   * a collection that holds itself, directly or below, is
#     `RECURSIVE_OBJECT` (each object is marked while it is open);
#   * collections nest at most `MAX_NESTING` deep (`NESTING_TOO_DEEP`), so
#     the reader recurses at most that deep;
#   * objects may be referenced more than once (Apple's writer shares equal
#     strings, numbers, dates and data), but the values built from one list
#     never outnumber its bytes (`TOO_MANY_VALUES`), so a small list cannot
#     build a large tree by sharing collections. Every list a writer makes
#     without sharing a collection builds at most one value per reference,
#     and each reference takes at least a byte.
# =============================================================================

from std.memory import bitcast

from plist.date import _date_from_plist_seconds
from plist.error import PlistError, PlistRefusal, _hex_digit
from plist.value import PlistKind, PlistValue


comptime MAX_NESTING: Int = 128
"""How deep arrays and dictionaries may nest, in either form: a list whose
top value is an array of arrays nested this deep reads, one more level is
refused `NESTING_TOO_DEEP`."""

comptime _MAGIC = "bplist00"
comptime _HEADER = 8
comptime _TRAILER = 32


def read_plist_binary(bytes: Span[UInt8, _]) raises PlistError -> PlistValue:
    """The value of the binary property list `bytes`. Raises a `PlistError`:
    `BAD_MAGIC`, `BAD_TRAILER`, `BAD_OFFSET_TABLE` and `BAD_REFERENCE` for
    the frame, and for an object `BAD_OBJECT`, `BAD_STRING`, `BAD_DATE`,
    `BAD_STRUCTURE`, `INTEGER_RANGE`, `RECURSIVE_OBJECT`,
    `NESTING_TOO_DEEP` or `TOO_MANY_VALUES`."""
    if not _has_magic(bytes):
        raise PlistError(
            PlistRefusal.BAD_MAGIC,
            String("the bytes do not start with ", _MAGIC),
        )
    if len(bytes) < _HEADER + _TRAILER:
        raise PlistError(
            PlistRefusal.BAD_TRAILER,
            String(
                "a binary list of ",
                len(bytes),
                " bytes has no room for its 32-byte trailer",
            ),
        )
    var trailer = len(bytes) - _TRAILER
    var offset_size = Int(bytes[trailer + 6])
    var ref_size = Int(bytes[trailer + 7])
    if not _is_int_size(offset_size):
        raise PlistError(
            PlistRefusal.BAD_TRAILER,
            String(
                "the trailer gives offset-table entries of ",
                offset_size,
                " bytes, not 1, 2, 3, 4 or 8",
            ),
        )
    if not _is_int_size(ref_size):
        raise PlistError(
            PlistRefusal.BAD_TRAILER,
            String(
                "the trailer gives object references of ",
                ref_size,
                " bytes, not 1, 2, 3, 4 or 8",
            ),
        )
    var count = _be(bytes, trailer + 8, 8)
    var top = _be(bytes, trailer + 16, 8)
    var table_at = _be(bytes, trailer + 24, 8)
    if (
        table_at > UInt64(trailer)
        or count > UInt64((trailer - Int(table_at)) // offset_size)
    ):
        raise PlistError(
            PlistRefusal.BAD_OFFSET_TABLE,
            String(
                "the offset table at byte ",
                table_at,
                " (",
                count,
                " entries of size ",
                offset_size,
                ") runs into the trailer at byte ",
                trailer,
            ),
        )
    var table = Int(table_at)
    var offsets = List[Int](capacity=Int(count))
    for i in range(Int(count)):
        var entry = _be(bytes, table + i * offset_size, offset_size)
        if entry < UInt64(_HEADER) or entry >= table_at:
            raise PlistError(
                PlistRefusal.BAD_OFFSET_TABLE,
                String(
                    "entry ",
                    i,
                    " of the offset table points to byte ",
                    entry,
                    ", outside the objects (bytes 8 to ",
                    table,
                    ")",
                ),
            )
        offsets.append(Int(entry))
    if top >= count:
        raise PlistError(
            PlistRefusal.BAD_REFERENCE,
            String(
                "the top object ", top, " is not one of the ", count, " objects"
            ),
        )
    var reader = _Reader(offsets^, ref_size, trailer, len(bytes))
    return reader.object(bytes, Int(top), 0)


def _has_magic(bytes: Span[UInt8, _]) -> Bool:
    """True when `bytes` start with `bplist00`."""
    var magic = _MAGIC.as_bytes()
    if len(bytes) < len(magic):
        return False
    for i in range(len(magic)):
        if bytes[i] != magic[i]:
            return False
    return True


def _is_int_size(size: Int) -> Bool:
    return size == 1 or size == 2 or size == 3 or size == 4 or size == 8


def _be(bytes: Span[UInt8, _], at: Int, size: Int) -> UInt64:
    """The big-endian unsigned number of the `size` bytes at `at`, which the
    caller has checked lie inside `bytes`."""
    var value: UInt64 = 0
    for i in range(at, at + size):
        value = (value << 8) | UInt64(bytes[i])
    return value


struct _Reader:
    """The objects of one list: their offsets, which are open (to refuse a
    collection that holds itself), the reference size, where the trailer
    starts, and how many more values may be built."""

    var offsets: List[Int]
    var open: List[Bool]
    var ref_size: Int
    var trailer: Int
    var values_left: Int

    def __init__(
        out self,
        var offsets: List[Int],
        ref_size: Int,
        trailer: Int,
        size: Int,
    ):
        self.open = List[Bool](length=len(offsets), fill=False)
        self.offsets = offsets^
        self.ref_size = ref_size
        self.trailer = trailer
        self.values_left = size

    def object(
        mut self, bytes: Span[UInt8, _], index: Int, depth: Int
    ) raises PlistError -> PlistValue:
        """The value of object `index`, which stands inside `depth` arrays
        and dictionaries."""
        self.values_left -= 1
        if self.values_left < 0:
            raise PlistError(
                PlistRefusal.TOO_MANY_VALUES,
                String(
                    "the list builds more values than its ",
                    len(bytes),
                    " bytes",
                ),
            )
        var at = self.offsets[index]
        var marker = Int(bytes[at])
        var kind = marker >> 4
        var low = marker & 0x0F
        var body = at + 1
        if marker == 0x08 or marker == 0x09:
            return PlistValue(boolean=marker == 0x09)
        if kind == 0x1 and low <= 3:
            var size = 1 << low
            self._need(at, body, UInt64(size))
            var bits = _be(bytes, body, size)
            if low == 3:
                return PlistValue(integer=Int64(bits))
            return PlistValue(unsigned=bits)
        if marker == 0x14:
            self._need(at, body, 16)
            if _be(bytes, body, 8) != 0:
                raise PlistError(
                    PlistRefusal.INTEGER_RANGE,
                    String(
                        "the 16-byte integer at byte ",
                        at,
                        " is outside the 64-bit unsigned range",
                    ),
                )
            return PlistValue(unsigned=_be(bytes, body + 8, 8))
        if marker == 0x22:
            self._need(at, body, 4)
            var single = bitcast[DType.float32](
                UInt32(_be(bytes, body, 4))
            )
            return PlistValue(real=Float64(single))
        if marker == 0x23:
            self._need(at, body, 8)
            return PlistValue(real=bitcast[DType.float64](_be(bytes, body, 8)))
        if marker == 0x33:
            self._need(at, body, 8)
            var seconds = bitcast[DType.float64](_be(bytes, body, 8))
            return PlistValue(date=_date_from_plist_seconds(seconds, at))
        if kind == 0x4 or kind == 0x5:
            var length = self._length(bytes, at, low)
            var start = body if low != 0x0F else self._after_length(bytes, at)
            self._need(at, start, length)
            var raw = List[UInt8](capacity=Int(length))
            for i in range(start, start + Int(length)):
                raw.append(bytes[i])
            if kind == 0x4:
                return PlistValue(data=raw)
            return PlistValue(string=_utf8(raw^, at))
        if kind == 0x6:
            var units = self._length(bytes, at, low)
            var start = body if low != 0x0F else self._after_length(bytes, at)
            if units > UInt64((self.trailer - start) // 2):
                raise _runs_into_trailer(at)
            return PlistValue(string=_utf16(bytes, start, Int(units), at))
        if kind == 0x8 and low < 8:
            self._need(at, body, UInt64(low + 1))
            return PlistValue(uid=_be(bytes, body, low + 1))
        if kind == 0xA or kind == 0xD:
            return self._collection(bytes, index, depth)
        raise PlistError(
            PlistRefusal.BAD_OBJECT,
            String(
                "the object at byte ",
                at,
                " has the marker 0x",
                chr(Int(_hex_digit(UInt8(marker >> 4)))),
                chr(Int(_hex_digit(UInt8(marker & 0x0F)))),
                ", which this reader does not read",
            ),
        )

    def _collection(
        mut self, bytes: Span[UInt8, _], index: Int, depth: Int
    ) raises PlistError -> PlistValue:
        """The array or dictionary at object `index`."""
        var at = self.offsets[index]
        var marker = Int(bytes[at])
        var is_array = marker >> 4 == 0xA
        var low = marker & 0x0F
        if depth >= MAX_NESTING:
            raise PlistError(
                PlistRefusal.NESTING_TOO_DEEP,
                String(
                    "arrays and dictionaries nest deeper than ", MAX_NESTING
                ),
            )
        if self.open[index]:
            raise PlistError(
                PlistRefusal.RECURSIVE_OBJECT,
                String("the object at byte ", at, " holds itself"),
            )
        var length = self._length(bytes, at, low)
        var start = at + 1 if low != 0x0F else self._after_length(bytes, at)
        var per_entry = 1 if is_array else 2
        if length > UInt64(
            (self.trailer - start) // (self.ref_size * per_entry)
        ):
            raise _runs_into_trailer(at)
        var refs = List[Int](capacity=Int(length) * per_entry)
        for i in range(Int(length) * per_entry):
            var target = _be(bytes, start + i * self.ref_size, self.ref_size)
            if target >= UInt64(len(self.offsets)):
                raise PlistError(
                    PlistRefusal.BAD_REFERENCE,
                    String(
                        "the object at byte ",
                        at,
                        " refers to object ",
                        target,
                        ", not one of the ",
                        len(self.offsets),
                        " objects",
                    ),
                )
            refs.append(Int(target))
        self.open[index] = True
        var value: PlistValue
        if is_array:
            value = PlistValue(PlistKind.ARRAY)
            for i in range(len(refs)):
                value.append(self.object(bytes, refs[i], depth + 1))
        else:
            value = PlistValue(PlistKind.DICTIONARY)
            var pairs = Int(length)
            for i in range(pairs):
                var key = self.object(bytes, refs[i], depth + 1)
                if key.kind() != PlistKind.STRING:
                    raise PlistError(
                        PlistRefusal.BAD_STRUCTURE,
                        String(
                            "the dictionary at byte ",
                            at,
                            " has a key of the kind ",
                            key.kind(),
                            ", not a string",
                        ),
                    )
                value.insert(
                    key.as_string(),
                    self.object(bytes, refs[pairs + i], depth + 1),
                )
        self.open[index] = False
        return value^

    def _length(
        self, bytes: Span[UInt8, _], at: Int, low: Int
    ) raises PlistError -> UInt64:
        """The length of the object at `at` whose marker's low nibble is
        `low`: the nibble itself, or, when it is 0xF, the integer after the
        marker (its size is 2 to the power of that byte's low two bits)."""
        if low != 0x0F:
            return UInt64(low)
        # The byte after the marker lies before the trailer: the marker lies
        # before the offset table, which holds at least the top object's
        # entry.
        var size = 1 << (Int(bytes[at + 1]) & 0x03)
        self._need(at, at + 2, UInt64(size))
        return _be(bytes, at + 2, size)

    def _after_length(self, bytes: Span[UInt8, _], at: Int) -> Int:
        """Where the content starts of the object at `at` whose length
        follows its marker (`_length` has checked it lies in the list)."""
        return at + 2 + (1 << (Int(bytes[at + 1]) & 0x03))

    def _need(self, at: Int, start: Int, length: UInt64) raises PlistError:
        """Refuses an object at `at` whose `length` bytes from `start` run
        into the trailer."""
        if length > UInt64(self.trailer - start):
            raise _runs_into_trailer(at)


def _runs_into_trailer(at: Int) -> PlistError:
    return PlistError(
        PlistRefusal.BAD_OBJECT,
        String("the object at byte ", at, " runs into the trailer"),
    )


def _bad_string(at: Int, form: String) -> PlistError:
    return PlistError(
        PlistRefusal.BAD_STRING,
        String("the string at byte ", at, " is not ", form),
    )


@no_inline
def _decode_utf8(raw: List[UInt8]) raises -> String:
    """`raw` as text; raises when it is not UTF-8. Kept out of line so the
    `try:` body of `_utf8` holds one call, whose error flag is the branch
    the branch-coverage classifier reads there."""
    return String(StringSlice(from_utf8=Span(raw)))


def _utf8(var raw: List[UInt8], at: Int) raises PlistError -> String:
    """The bytes of an ASCII-form string, which must be UTF-8 (the Rust crate
    reads them with `String::from_utf8`)."""
    try:
        return _decode_utf8(raw)
    except:
        raise _bad_string(at, "UTF-8")


def _utf16(
    bytes: Span[UInt8, _], start: Int, units: Int, at: Int
) raises PlistError -> String:
    """The UTF-8 text of `units` big-endian UTF-16 code units at `start`; an
    unpaired surrogate is refused."""
    var out = List[UInt8](capacity=units * 3)
    var i = 0
    while i < units:
        var unit = Int(_be(bytes, start + 2 * i, 2))
        i += 1
        var code = unit
        if unit >= 0xD800 and unit <= 0xDBFF:
            if i == units:
                raise _bad_string(at, "UTF-16")
            var low = Int(_be(bytes, start + 2 * i, 2))
            if low < 0xDC00 or low > 0xDFFF:
                raise _bad_string(at, "UTF-16")
            i += 1
            code = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
        elif unit >= 0xDC00 and unit <= 0xDFFF:
            raise _bad_string(at, "UTF-16")
        _append_utf8(out, code)
    return String(unsafe_from_utf8=Span(out))


def _append_utf8(mut out: List[UInt8], code: Int):
    """Appends the UTF-8 bytes of the scalar value `code`."""
    if code < 0x80:
        out.append(UInt8(code))
    elif code < 0x800:
        out.append(UInt8(0xC0 | (code >> 6)))
        out.append(UInt8(0x80 | (code & 0x3F)))
    elif code < 0x10000:
        out.append(UInt8(0xE0 | (code >> 12)))
        out.append(UInt8(0x80 | ((code >> 6) & 0x3F)))
        out.append(UInt8(0x80 | (code & 0x3F)))
    else:
        out.append(UInt8(0xF0 | (code >> 18)))
        out.append(UInt8(0x80 | ((code >> 12) & 0x3F)))
        out.append(UInt8(0x80 | ((code >> 6) & 0x3F)))
        out.append(UInt8(0x80 | (code & 0x3F)))
