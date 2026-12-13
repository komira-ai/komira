# =============================================================================
# toml/value.mojo — `TomlValue`, a parsed TOML document and every value in it.
# =============================================================================
#
# A tagged value: the `TomlKind` says which of TOML's ten kinds it is. A table
# keeps its keys in document order (the order each key was first defined) with
# its values beside them; an array keeps its elements. The document itself is
# a table.
#
# Accessors refuse a value of another kind with `WRONG_KIND`, a missing key
# with `NO_SUCH_KEY` and an index past the end with `INDEX_OUT_OF_RANGE`; those
# errors have no line and column (0). `get` and `at` return a reference into
# the value, so reading a nested table copies nothing.
#
# A value to write is built with the keyword constructors (`string=`,
# `integer=`, `boolean=`, `strings=`) and `TomlValue(TomlKind.TABLE)`, and a
# table is filled with `set` (write.mojo writes it).
#
# Encapsulation: an owned recursive value over owned `String` and `List`
# storage; no pointers. The parser (parse.mojo and numbers.mojo) builds it
# with `TomlValue(kind)` and fills its underscore-named fields.
# =============================================================================

from toml.datetime import TomlDateTime
from toml.error import TomlError, TomlRefusal, _quoted


@fieldwise_init
struct TomlKind(Equatable, ImplicitlyCopyable, Writable):
    """Which kind a `TomlValue` is. It writes the kind's name as the TOML
    specification spells it (`string`, `offset date-time`, `table`, ...)."""

    var _value: Int

    comptime STRING = TomlKind(0)
    comptime INTEGER = TomlKind(1)
    comptime FLOAT = TomlKind(2)
    comptime BOOLEAN = TomlKind(3)
    comptime OFFSET_DATETIME = TomlKind(4)
    comptime LOCAL_DATETIME = TomlKind(5)
    comptime LOCAL_DATE = TomlKind(6)
    comptime LOCAL_TIME = TomlKind(7)
    comptime ARRAY = TomlKind(8)
    comptime TABLE = TomlKind(9)

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def is_datetime(self) -> Bool:
        """True for the four date and time kinds."""
        return self._value >= 4 and self._value <= 7

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("string")
        elif self._value == 1:
            writer.write("integer")
        elif self._value == 2:
            writer.write("float")
        elif self._value == 3:
            writer.write("boolean")
        elif self._value == 4:
            writer.write("offset date-time")
        elif self._value == 5:
            writer.write("local date-time")
        elif self._value == 6:
            writer.write("local date")
        elif self._value == 7:
            writer.write("local time")
        elif self._value == 8:
            writer.write("array")
        else:
            writer.write("table")


struct TomlValue(Copyable, Movable, Sized):
    """One TOML value: a string, integer, float, boolean, one of the four date
    and time kinds, an array or a table. `parse_toml` returns the document,
    a table."""

    var _kind: TomlKind
    var _text: String
    var _int: Int64
    var _float: Float64
    var _bool: Bool
    var _datetime: TomlDateTime
    # An array's elements, or a table's values beside `_keys`.
    var _items: List[TomlValue]
    var _keys: List[String]

    def __init__(out self, kind: TomlKind):
        """An empty value of `kind`. `TomlValue(TomlKind.TABLE)` is an empty
        table, for `set`; the parser fills in the others."""
        self._kind = kind
        self._text = String()
        self._int = 0
        self._float = 0.0
        self._bool = False
        self._datetime = TomlDateTime()
        self._items = List[TomlValue]()
        self._keys = List[String]()

    def __init__(out self, *, string: String):
        """A string holding `string`."""
        self = Self(TomlKind.STRING)
        self._text = string.copy()

    def __init__(out self, *, integer: Int64):
        """An integer holding `integer`."""
        self = Self(TomlKind.INTEGER)
        self._int = integer

    def __init__(out self, *, boolean: Bool):
        """A boolean holding `boolean`."""
        self = Self(TomlKind.BOOLEAN)
        self._bool = boolean

    def __init__(out self, *, strings: List[String]):
        """An array of strings, one element per member of `strings`, in
        order."""
        self = Self(TomlKind.ARRAY)
        for i in range(len(strings)):
            self._items.append(TomlValue(string=strings[i]))

    def __init__(out self, *, copy: Self):
        """Deep copy, field by field, through the elements. Spelled out so the
        copy of the recursive `_items` list is never a byte copy that shares
        the elements' heap buffers (the same pin as `json.JsonValue`)."""
        self._kind = copy._kind
        self._text = copy._text.copy()
        self._int = copy._int
        self._float = copy._float
        self._bool = copy._bool
        self._datetime = copy._datetime
        self._items = copy._items.copy()
        self._keys = copy._keys.copy()

    # =========================================================================
    # Kind and scalars.
    # =========================================================================

    def kind(self) -> TomlKind:
        """Which of TOML's ten kinds this value is."""
        return self._kind

    def as_string(self) raises TomlError -> String:
        """A string's text, its escapes already decoded."""
        self._expect(TomlKind.STRING)
        return self._text.copy()

    def as_int(self) raises TomlError -> Int64:
        """An integer's value."""
        self._expect(TomlKind.INTEGER)
        return self._int

    def as_float(self) raises TomlError -> Float64:
        """A float's value (`inf`, `-inf` and `nan` included). An integer is
        refused: TOML keeps the two kinds apart."""
        self._expect(TomlKind.FLOAT)
        return self._float

    def as_bool(self) raises TomlError -> Bool:
        """A boolean's value."""
        self._expect(TomlKind.BOOLEAN)
        return self._bool

    def as_datetime(self) raises TomlError -> TomlDateTime:
        """The value of any of the four date and time kinds."""
        if not self._kind.is_datetime():
            raise _wrong_kind("a date or time", self._kind)
        return self._datetime

    # =========================================================================
    # Tables and arrays.
    # =========================================================================

    def __len__(self) -> Int:
        """The number of keys of a table or elements of an array; 0 for any
        other kind."""
        return len(self._items)

    def keys(self) raises TomlError -> List[String]:
        """A table's keys, in the order each was first defined."""
        self._expect(TomlKind.TABLE)
        return self._keys.copy()

    def has(self, key: String) -> Bool:
        """True when this value is a table that holds `key`."""
        if self._kind != TomlKind.TABLE:
            return False
        return self._find(key) >= 0

    def get(
        self, key: String
    ) raises TomlError -> ref [origin_of(self._items[0])] TomlValue:
        """The value of `key` in a table."""
        self._expect(TomlKind.TABLE)
        var i = self._find(key)
        if i < 0:
            raise TomlError(
                TomlRefusal.NO_SUCH_KEY,
                0,
                0,
                String("the table has no key ", _quoted(key)),
            )
        return self._items[i]

    def at(
        self, index: Int
    ) raises TomlError -> ref [origin_of(self._items[0])] TomlValue:
        """Element `index` (from 0) of an array."""
        self._expect(TomlKind.ARRAY)
        if index < 0 or index >= len(self._items):
            raise TomlError(
                TomlRefusal.INDEX_OUT_OF_RANGE,
                0,
                0,
                String(
                    "index ",
                    index,
                    " is outside the array of ",
                    len(self._items),
                    " elements",
                ),
            )
        return self._items[index]

    def set(mut self, var key: String, var value: TomlValue) raises TomlError:
        """Sets `key` of a table to `value`. A new key goes after the others;
        a key the table holds keeps its place and takes the new value. Any
        other kind is refused with `WRONG_KIND`."""
        self._expect(TomlKind.TABLE)
        var i = self._find(key)
        if i >= 0:
            self._items[i] = value^
            return
        self._keys.append(key^)
        self._items.append(value^)

    # `List.__getitem__` returns a reference whose origin is the list's
    # element origin, not the list's own, so the accessors above spell it as
    # `origin_of(self._items[0])`: a compile-time projection, no index is read.

    # An explicit destructor breaks the Deinitable check on the recursive
    # `List[TomlValue]` field (as in `json.JsonValue`). Field destructors
    # still run.
    def __deinit__(deinit self):
        pass

    # =========================================================================
    # Internals.
    # =========================================================================

    def _expect(self, kind: TomlKind) raises TomlError:
        if self._kind != kind:
            raise _wrong_kind(String(kind), self._kind)

    def _find(self, key: String) -> Int:
        for i in range(len(self._keys)):
            if self._keys[i] == key:
                return i
        return -1


def _wrong_kind(wanted: String, found: TomlKind) -> TomlError:
    return TomlError(
        TomlRefusal.WRONG_KIND,
        0,
        0,
        String("expected ", wanted, ", found ", found),
    )
