# =============================================================================
# plist/value.mojo — `PlistValue`, a property list and every value in it.
# =============================================================================
#
# A tagged value: the `PlistKind` says which of the nine kinds it is, the
# kinds of Rust's `plist::Value`. A dictionary keeps its keys in the order
# each was first inserted, with its values beside them and an index from key
# to place; inserting a key it holds replaces that key's value in place (the
# `IndexMap` insert of the Rust crate). An array keeps its elements. An
# integer is any value of the 64-bit signed or unsigned range, as the Rust
# crate's `Integer`: `as_signed` and `as_unsigned` refuse one outside their
# range with `INTEGER_RANGE`.
#
# Accessors refuse a value of another kind with `WRONG_KIND`, a missing key
# with `NO_SUCH_KEY` and an index past the end with `INDEX_OUT_OF_RANGE`.
# `get` and `at` return a reference into the value, so reading a nested
# dictionary copies nothing.
#
# Two values are equal when they are of the same kind and hold the same
# value; dictionaries are equal when they hold the same keys with equal
# values, in any order, and reals compare as doubles (a NaN equals nothing),
# as `PartialEq` of the Rust crate's `Value` compares them.
#
# A value to write is built with the keyword constructors and
# `PlistValue(PlistKind.ARRAY)` or `PlistValue(PlistKind.DICTIONARY)`, then
# `append` and `insert`.
#
# Encapsulation: an owned recursive value over owned `String`, `List` and
# `Dict` storage; no pointers. The readers fill it through the same
# constructors and `append` and `insert`.
# =============================================================================

from std.collections import Dict

from plist.date import PlistDate
from plist.error import PlistError, PlistRefusal, _quoted


@fieldwise_init
struct PlistKind(Equatable, ImplicitlyCopyable, Writable):
    """Which kind a `PlistValue` is. It writes the kind's name (`string`,
    `dictionary`, `uid`, ...)."""

    var _value: Int

    comptime ARRAY = PlistKind(0)
    comptime DICTIONARY = PlistKind(1)
    comptime BOOLEAN = PlistKind(2)
    comptime DATA = PlistKind(3)
    comptime DATE = PlistKind(4)
    comptime REAL = PlistKind(5)
    comptime INTEGER = PlistKind(6)
    comptime STRING = PlistKind(7)
    comptime UID = PlistKind(8)
    """A keyed archiver's object reference; only the binary form holds one."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        var names: List[String] = [
            "array",
            "dictionary",
            "boolean",
            "data",
            "date",
            "real",
            "integer",
            "string",
            "uid",
        ]
        writer.write(names[self._value])


struct PlistValue(Copyable, Equatable, Movable, Sized):
    """One value of a property list: an array, a dictionary, a boolean, data,
    a date, a real, an integer, a string or a UID. The readers return the
    list's top value."""

    var _kind: PlistKind
    var _text: String
    var _bool: Bool
    # An integer's bits as a UInt64, and whether it is negative (then the
    # bits are those of an Int64); a UID's value.
    var _bits: UInt64
    var _negative: Bool
    var _real: Float64
    var _date: PlistDate
    var _data: List[UInt8]
    # An array's elements, or a dictionary's values beside `_keys`.
    var _items: List[PlistValue]
    var _keys: List[String]
    var _index: Dict[String, Int]

    def __init__(out self, kind: PlistKind):
        """An empty value of `kind`: an empty array or dictionary, for
        `append` and `insert`; `false`, zero, an empty string or data, the
        Unix epoch, for the other kinds."""
        self._kind = kind
        self._text = String()
        self._bool = False
        self._bits = 0
        self._negative = False
        self._real = 0.0
        self._date = PlistDate(unix_seconds=0)
        self._data = List[UInt8]()
        self._items = List[PlistValue]()
        self._keys = List[String]()
        self._index = Dict[String, Int]()

    def __init__(out self, *, string: String):
        """A string holding `string`."""
        self = Self(PlistKind.STRING)
        self._text = string.copy()

    def __init__(out self, *, boolean: Bool):
        """A boolean holding `boolean`."""
        self = Self(PlistKind.BOOLEAN)
        self._bool = boolean

    def __init__(out self, *, integer: Int64):
        """An integer holding `integer`."""
        self = Self(PlistKind.INTEGER)
        self._negative = integer < 0
        self._bits = UInt64(integer)

    def __init__(out self, *, unsigned: UInt64):
        """An integer holding `unsigned`, which may lie above the 64-bit
        signed range."""
        self = Self(PlistKind.INTEGER)
        self._bits = unsigned

    def __init__(out self, *, real: Float64):
        """A real holding `real`."""
        self = Self(PlistKind.REAL)
        self._real = real

    def __init__(out self, *, date: PlistDate):
        """A date holding `date`."""
        self = Self(PlistKind.DATE)
        self._date = date

    def __init__(out self, *, data: List[UInt8]):
        """Data holding a copy of `data`."""
        self = Self(PlistKind.DATA)
        self._data = data.copy()

    def __init__(out self, *, uid: UInt64):
        """A UID holding `uid`."""
        self = Self(PlistKind.UID)
        self._bits = uid

    def __init__(out self, *, copy: Self):
        """Deep copy, field by field, through the elements. Spelled out so the
        copy of the recursive `_items` list is never a byte copy that shares
        the elements' heap buffers (the same pin as `toml.TomlValue`)."""
        self._kind = copy._kind
        self._text = copy._text.copy()
        self._bool = copy._bool
        self._bits = copy._bits
        self._negative = copy._negative
        self._real = copy._real
        self._date = copy._date
        self._data = copy._data.copy()
        self._items = copy._items.copy()
        self._keys = copy._keys.copy()
        self._index = copy._index.copy()

    # =========================================================================
    # Kind and scalars.
    # =========================================================================

    def kind(self) -> PlistKind:
        """Which of the nine kinds this value is."""
        return self._kind

    def as_string(self) raises PlistError -> String:
        """A string's text."""
        self._expect(PlistKind.STRING)
        return self._text.copy()

    def as_bool(self) raises PlistError -> Bool:
        """A boolean's value."""
        self._expect(PlistKind.BOOLEAN)
        return self._bool

    def as_signed(self) raises PlistError -> Int64:
        """An integer's value as an `Int64`; one above the 64-bit signed range
        is refused `INTEGER_RANGE`."""
        self._expect(PlistKind.INTEGER)
        if not self._negative and self._bits > UInt64(Int64.MAX):
            raise PlistError(
                PlistRefusal.INTEGER_RANGE,
                String(
                    "the integer ", self._bits, " is above the 64-bit signed range"
                ),
            )
        return Int64(self._bits)

    def as_unsigned(self) raises PlistError -> UInt64:
        """An integer's value as a `UInt64`; a negative one is refused
        `INTEGER_RANGE`."""
        self._expect(PlistKind.INTEGER)
        if self._negative:
            raise PlistError(
                PlistRefusal.INTEGER_RANGE,
                String("the integer ", Int64(self._bits), " is negative"),
            )
        return self._bits

    def as_real(self) raises PlistError -> Float64:
        """A real's value. An integer is refused: the two kinds are apart."""
        self._expect(PlistKind.REAL)
        return self._real

    def as_date(self) raises PlistError -> PlistDate:
        """A date's instant."""
        self._expect(PlistKind.DATE)
        return self._date

    def as_data(self) raises PlistError -> List[UInt8]:
        """A copy of data's bytes."""
        self._expect(PlistKind.DATA)
        return self._data.copy()

    def as_uid(self) raises PlistError -> UInt64:
        """A UID's value."""
        self._expect(PlistKind.UID)
        return self._bits

    # =========================================================================
    # Arrays and dictionaries.
    # =========================================================================

    def __len__(self) -> Int:
        """The number of keys of a dictionary or elements of an array; 0 for
        any other kind."""
        return len(self._items)

    def keys(self) raises PlistError -> List[String]:
        """A dictionary's keys, in the order each was first inserted."""
        self._expect(PlistKind.DICTIONARY)
        return self._keys.copy()

    def has(self, key: String) -> Bool:
        """True when this value is a dictionary that holds `key`."""
        return self._kind == PlistKind.DICTIONARY and key in self._index

    def get(
        self, key: String
    ) raises PlistError -> ref [origin_of(self._items[0])] PlistValue:
        """The value of `key` in a dictionary."""
        self._expect(PlistKind.DICTIONARY)
        var at = self._index.get(key)
        if not at:
            raise PlistError(
                PlistRefusal.NO_SUCH_KEY,
                String("the dictionary has no key ", _quoted(key)),
            )
        return self._items[at.value()]

    def at(
        self, index: Int
    ) raises PlistError -> ref [origin_of(self._items[0])] PlistValue:
        """Element `index` (from 0) of an array."""
        self._expect(PlistKind.ARRAY)
        if index < 0 or index >= len(self._items):
            raise PlistError(
                PlistRefusal.INDEX_OUT_OF_RANGE,
                String(
                    "index ",
                    index,
                    " is outside the array of ",
                    len(self._items),
                    " elements",
                ),
            )
        return self._items[index]

    def append(mut self, var value: PlistValue) raises PlistError:
        """Adds `value` at the end of an array; any other kind is refused
        `WRONG_KIND`."""
        self._expect(PlistKind.ARRAY)
        self._items.append(value^)

    def insert(mut self, var key: String, var value: PlistValue) raises PlistError:
        """Sets `key` of a dictionary to `value`. A new key goes after the
        others; a key the dictionary holds keeps its place and takes the new
        value. Any other kind is refused `WRONG_KIND`."""
        self._expect(PlistKind.DICTIONARY)
        var at = self._index.get(key)
        if at:
            self._items[at.value()] = value^
            return
        self._index[key] = len(self._keys)
        self._keys.append(key^)
        self._items.append(value^)

    # =========================================================================
    # Equality.
    # =========================================================================

    def __eq__(self, other: Self) -> Bool:
        if self._kind != other._kind:
            return False
        var kind = self._kind
        if kind == PlistKind.ARRAY:
            if len(self._items) != len(other._items):
                return False
            for i in range(len(self._items)):
                if self._items[i] != other._items[i]:
                    return False
            return True
        if kind == PlistKind.DICTIONARY:
            if len(self._items) != len(other._items):
                return False
            for i in range(len(self._keys)):
                var at = other._index.get(self._keys[i])
                if not at:
                    return False
                if self._items[i] != other._items[at.value()]:
                    return False
            return True
        if kind == PlistKind.BOOLEAN:
            return self._bool == other._bool
        if kind == PlistKind.DATA:
            return self._data == other._data
        if kind == PlistKind.DATE:
            return self._date == other._date
        if kind == PlistKind.REAL:
            return self._real == other._real
        if kind == PlistKind.STRING:
            return self._text == other._text
        # INTEGER and UID: the same bits, and the same sign for an integer.
        return self._bits == other._bits and self._negative == other._negative

    # An explicit destructor breaks the Deinitable check on the recursive
    # `List[PlistValue]` field (as in `toml.TomlValue`). Field destructors
    # still run.
    def __deinit__(deinit self):
        pass

    # `List.__getitem__` returns a reference whose origin is the list's
    # element origin, not the list's own, so the accessors above spell it as
    # `origin_of(self._items[0])`: a compile-time projection, no index is read.

    # =========================================================================
    # Internals.
    # =========================================================================

    def _expect(self, kind: PlistKind) raises PlistError:
        if self._kind != kind:
            raise _wrong_kind(String(kind), self._kind)


def _wrong_kind(wanted: String, found: PlistKind) -> PlistError:
    return PlistError(
        PlistRefusal.WRONG_KIND,
        String("expected ", wanted, ", found ", found),
    )
