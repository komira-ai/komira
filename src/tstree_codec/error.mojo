# =============================================================================
# tstree_codec/error.mojo — why a tree list, a manifest or a path was refused.
# =============================================================================
#
# Every refusal of the package is a `TstreeError`: a `TstreeRefusal` that
# names the rule broken, the number of the line, entry, key, range, pack or
# section it is about (or -1), and a message. A refusal of a format has
# tierstore's message for the same input (`crates/tierstore/src/tree_list*.rs`,
# `tree_manifest.rs` and `crates/tierstore-list/src/error.rs` of
# komira-ai/tierstore), so a log line reads the same from either
# implementation; the text a JSON line is malformed with, and the refusals of
# a path of `ListImage.find`, are this package's own.
#
# Four refusals are a list this release does not read, rather than bytes that
# are wrong (`unsupported()`): tierstore's `ListVersionUnsupported`, on which
# its CAS service takes its miss path.
# =============================================================================


@fieldwise_init
struct TstreeRefusal(Equatable, ImplicitlyCopyable, Writable):
    """The rule a list, a manifest or a path broke: one of the values below.
    It writes its name (`BAD_MAGIC`, `NO_END`, ...)."""

    var _value: Int

    # --- the version 1 list --------------------------------------------------
    comptime TOO_LARGE = TstreeRefusal(0)
    """A list over `MAX_TREE_LIST_BYTES`."""
    comptime DIGEST_MISMATCH = TstreeRefusal(1)
    """Bytes that do not hash to the digest of the key they were read from."""
    comptime NO_END = TstreeRefusal(2)
    """A version 1 list that does not end with a newline."""
    comptime MALFORMED_LINE = TstreeRefusal(3)
    """A line that is not a JSON object, or a member of the wrong type."""
    comptime MISSING = TstreeRefusal(4)
    """A member a line needs is absent."""
    comptime UNKNOWN_FORMAT = TstreeRefusal(5)
    """A header whose `format` is not `tierstore.tree-list`."""
    comptime UNSUPPORTED_VERSION = TstreeRefusal(6)
    """A version 1 header's, a manifest's or a version 2 list's version this
    reader does not read."""
    comptime UNKNOWN_KIND = TstreeRefusal(7)
    """An entry or a child of a kind this reader does not know."""
    comptime BAD_PATH = TstreeRefusal(8)
    """A path a tree may not have."""
    comptime BAD_TARGET = TstreeRefusal(9)
    """A link target that is empty, over 4096 bytes, or holds a NUL."""
    comptime BAD_MODE = TstreeRefusal(10)
    """A mode with a bit above 07777."""
    comptime MALFORMED_DIGEST = TstreeRefusal(11)
    """A `sha256` that is not 64 lowercase hex digits."""
    comptime KEY_AND_OFFSET = TstreeRefusal(12)
    """A file of size 0 with a key or an offset, or a larger one without
    both."""
    comptime RANGE_OVERFLOW = TstreeRefusal(13)
    """A file whose offset plus size does not fit in 64 bits."""
    comptime DUPLICATE = TstreeRefusal(14)
    """A path, or a name of a manifest, twice."""
    comptime UNSORTED = TstreeRefusal(15)
    """A path, or a name of a manifest, that sorts before the one before it."""
    comptime MISSING_SHA256 = TstreeRefusal(16)
    """A file of size above 0 with no `sha256`."""
    comptime NAME_TOO_LONG = TstreeRefusal(17)
    """A name over 255 bytes, which a version 2 record cannot hold."""

    # --- the version 1 tree manifest -----------------------------------------
    comptime MANIFEST_TOO_LARGE = TstreeRefusal(18)
    """A manifest over `MAX_MANIFEST_BYTES`."""
    comptime MALFORMED = TstreeRefusal(19)
    """A manifest that is not JSON, not its shape, or has a field of the
    wrong type."""
    comptime UNSUPPORTED_NAME = TstreeRefusal(20)
    """A manifest name that is empty, `.`, `..`, or holds a `/` or a NUL."""
    comptime EMPTY_FILE_WITH_SOURCE = TstreeRefusal(21)
    """A manifest file of size 0 that has a source."""
    comptime SOURCE_OVERFLOW = TstreeRefusal(22)
    """A manifest file whose source ends past 2^64."""
    comptime TREE_TOO_LARGE = TstreeRefusal(23)
    """A flattened tree of more than 2^24 - 1 entries."""
    comptime TREE_TOO_DEEP = TstreeRefusal(24)
    """A flattened tree deeper than 4096 levels."""
    comptime FETCH = TstreeRefusal(25)
    """The caller's source could not give a manifest."""

    # --- the version 2 list --------------------------------------------------
    comptime BAD_MAGIC = TstreeRefusal(26)
    """Bytes that do not begin with the magic of the format."""
    comptime HEADER_TRUNCATED = TstreeRefusal(27)
    """An object shorter than its header."""
    comptime REQUIRED_FLAGS = TstreeRefusal(28)
    """A required flag this reader does not know."""
    comptime MISALIGNED = TstreeRefusal(29)
    """A section whose offset is not a multiple of 8."""
    comptime OVERLAP = TstreeRefusal(30)
    """A section that begins before the end of the one before it."""
    comptime PAST_END = TstreeRefusal(31)
    """A section that ends past the end of the object."""
    comptime ENTRY_COUNT = TstreeRefusal(32)
    """An entry count of 0: there is always the root."""
    comptime DIGEST_COUNT = TstreeRefusal(33)
    """A digest table whose count is not the entry count."""
    comptime KEYS_LENGTH = TstreeRefusal(34)
    """Keys that do not end at the end of the key bytes."""
    comptime KEY_START = TstreeRefusal(35)
    """The first key of a version 2 list does not begin at 0."""
    comptime KEY_EMPTY = TstreeRefusal(36)
    """A key of no bytes."""
    comptime KEY_TOO_LONG = TstreeRefusal(37)
    """A key over 1024 bytes."""
    comptime KEY_NOT_UTF8 = TstreeRefusal(38)
    """A key that is not UTF-8."""
    comptime RANGE = TstreeRefusal(39)
    """A range that names no key or pack, is empty, or ends out of bounds."""
    comptime ROOT = TstreeRefusal(40)
    """Entry 0 is not a directory with parent 0 and no name."""
    comptime UNREACHABLE = TstreeRefusal(41)
    """A directory that no directory before it holds."""
    comptime CHILDREN = TstreeRefusal(42)
    """A directory's children not where the breadth-first order puts them."""
    comptime PARENT = TstreeRefusal(43)
    """A child whose parent is not the directory that holds it."""
    comptime NAME_BOUNDS = TstreeRefusal(44)
    """A name past the end of the names."""
    comptime BAD_NAME = TstreeRefusal(45)
    """A name that is empty, `.`, `..`, not UTF-8, or holds a `/` or NUL."""
    comptime NOT_ASCENDING = TstreeRefusal(46)
    """A name that does not sort after its sibling's before it."""
    comptime PATH_TOO_LONG = TstreeRefusal(47)
    """A path over 4096 bytes."""
    comptime NO_KEY = TstreeRefusal(48)
    """A file whose key number is not in the key table."""
    comptime EMPTY_DIGEST = TstreeRefusal(49)
    """A file of size 0 whose digest is not the SHA-256 of no bytes."""
    comptime TARGET = TstreeRefusal(50)
    """A link target that is empty, over 4096 bytes, out of the names, not
    UTF-8, or holds a NUL."""
    comptime ORPHANS = TstreeRefusal(51)
    """Entries in no directory's children."""
    comptime PATH_BYTES = TstreeRefusal(52)
    """Paths over `MAX_TREE_LIST_BYTES` together."""
    comptime TOO_MANY_ENTRIES = TstreeRefusal(53)
    """A tree of more entries than the caller's limit."""
    comptime DIRECTORY_TOO_LARGE = TstreeRefusal(54)
    """A directory of more children than the caller's limit."""
    comptime TOO_DEEP = TstreeRefusal(55)
    """A path of more names than the caller's limit."""

    # --- the L2 list ---------------------------------------------------------
    comptime V1_LIST = TstreeRefusal(56)
    """A version 1 or 2 list where an L2 list is read (unsupported)."""
    comptime MISSING_SIDECAR = TstreeRefusal(57)
    """No L2 sidecar for the tree (unsupported)."""
    comptime UNKNOWN_LIST_VERSION = TstreeRefusal(58)
    """An L2 major version this release does not read (unsupported)."""
    comptime UNKNOWN_CELL_DIGEST = TstreeRefusal(59)
    """An L2 cell digest function this release does not know
    (unsupported)."""
    comptime HEADER_LENGTH = TstreeRefusal(60)
    """An L2 header length below 192, not a multiple of 8, or past the end."""
    comptime CRC = TstreeRefusal(61)
    """An L2 header whose CRC-32C is not the one it holds."""
    comptime CELL_SHIFT = TstreeRefusal(62)
    """An L2 default cell shift other than 20."""
    comptime TOO_MANY = TstreeRefusal(63)
    """An L2 section count of 2^32 or more."""
    comptime EXTENSION_LENGTH = TstreeRefusal(64)
    """An L2 extension section whose length is not a multiple of 8."""
    comptime PACK_KEY_START = TstreeRefusal(65)
    """A pack's key does not begin where the one before it ends."""
    comptime PACK_KEY_LENGTH = TstreeRefusal(66)
    """A pack's key of no bytes, or over 1024."""
    comptime PACK_KEY_BOUNDS = TstreeRefusal(67)
    """A pack's key past the end of the keys."""
    comptime PACK_KEY_NOT_UTF8 = TstreeRefusal(68)
    """A pack's key that is not UTF-8."""
    comptime PACK_KEY_NOT_ASCENDING = TstreeRefusal(69)
    """A pack's key that does not sort after the one before it."""
    comptime PACK_EMPTY = TstreeRefusal(70)
    """A pack of size 0."""
    comptime PACK_CELL_SHIFT = TstreeRefusal(71)
    """A pack's cell shift other than 20."""
    comptime PACK_CELL_COUNT = TstreeRefusal(72)
    """A pack's cell count that is not that of its size."""
    comptime PACK_CELL_FIRST = TstreeRefusal(73)
    """A pack's first cell not where the cells of the packs before it end."""
    comptime CELL_TOTAL = TstreeRefusal(74)
    """A CELLS table that does not hold exactly the packs' cells."""
    comptime EXTENSION_TRUNCATED = TstreeRefusal(75)
    """An extension record that runs past the end of its section."""
    comptime EXTENSION_REQUIRED = TstreeRefusal(76)
    """An extension record with a required tag this reader does not know."""
    comptime NO_PACK = TstreeRefusal(77)
    """A file whose pack number is not in PACKS."""
    comptime OUTSIDE_PACK = TstreeRefusal(78)
    """A file whose bytes end past the end of its pack."""
    comptime WRONG_TREE = TstreeRefusal(79)
    """An L2 list of another tree than the one asked for."""
    comptime PROJECTION = TstreeRefusal(80)
    """An L2 list whose version 2 projection does not hash to its tree id."""

    # --- the L2 sidecar writer -----------------------------------------------
    comptime V2_NOT_V2 = TstreeRefusal(81)
    """Not a version 2 list, or shorter than its header."""
    comptime V2_VERSION = TstreeRefusal(82)
    """Not major 1, minor 0 and no flags."""
    comptime V2_LAYOUT = TstreeRefusal(83)
    """Sections not where the version 2 writer puts them."""
    comptime V2_COUNTS = TstreeRefusal(84)
    """An entry count of 0, or a digest count other than it."""
    comptime V2_KEYS = TstreeRefusal(85)
    """Keys that are not 1 to 1024 bytes of UTF-8, sorted, each once."""
    comptime V2_KEY_NUMBER = TstreeRefusal(86)
    """A file or range whose key number is past the keys."""
    comptime V2_EMPTY_RANGE = TstreeRefusal(87)
    """A range of no bytes."""
    comptime UNKNOWN_PACK = TstreeRefusal(88)
    """No cells of a pack the list names."""
    comptime EMPTY_PACK = TstreeRefusal(89)
    """A pack of size 0."""
    comptime CELL_COUNT = TstreeRefusal(90)
    """Cell digests that are not those of the pack's size."""
    comptime FILE_PAST_PACK = TstreeRefusal(91)
    """A file or range whose bytes end past the end of its pack."""

    # --- a path of an in-place list ------------------------------------------
    comptime NOT_A_DIRECTORY = TstreeRefusal(92)
    """A name of a path below a file or a link."""
    comptime NOT_FOUND = TstreeRefusal(93)
    """A name a directory of a path does not have."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        var names = materialize[_NAMES]()
        writer.write(names[self._value])


comptime _NAMES: List[StaticString] = [
    "TOO_LARGE",
    "DIGEST_MISMATCH",
    "NO_END",
    "MALFORMED_LINE",
    "MISSING",
    "UNKNOWN_FORMAT",
    "UNSUPPORTED_VERSION",
    "UNKNOWN_KIND",
    "BAD_PATH",
    "BAD_TARGET",
    "BAD_MODE",
    "MALFORMED_DIGEST",
    "KEY_AND_OFFSET",
    "RANGE_OVERFLOW",
    "DUPLICATE",
    "UNSORTED",
    "MISSING_SHA256",
    "NAME_TOO_LONG",
    "MANIFEST_TOO_LARGE",
    "MALFORMED",
    "UNSUPPORTED_NAME",
    "EMPTY_FILE_WITH_SOURCE",
    "SOURCE_OVERFLOW",
    "TREE_TOO_LARGE",
    "TREE_TOO_DEEP",
    "FETCH",
    "BAD_MAGIC",
    "HEADER_TRUNCATED",
    "REQUIRED_FLAGS",
    "MISALIGNED",
    "OVERLAP",
    "PAST_END",
    "ENTRY_COUNT",
    "DIGEST_COUNT",
    "KEYS_LENGTH",
    "KEY_START",
    "KEY_EMPTY",
    "KEY_TOO_LONG",
    "KEY_NOT_UTF8",
    "RANGE",
    "ROOT",
    "UNREACHABLE",
    "CHILDREN",
    "PARENT",
    "NAME_BOUNDS",
    "BAD_NAME",
    "NOT_ASCENDING",
    "PATH_TOO_LONG",
    "NO_KEY",
    "EMPTY_DIGEST",
    "TARGET",
    "ORPHANS",
    "PATH_BYTES",
    "TOO_MANY_ENTRIES",
    "DIRECTORY_TOO_LARGE",
    "TOO_DEEP",
    "V1_LIST",
    "MISSING_SIDECAR",
    "UNKNOWN_LIST_VERSION",
    "UNKNOWN_CELL_DIGEST",
    "HEADER_LENGTH",
    "CRC",
    "CELL_SHIFT",
    "TOO_MANY",
    "EXTENSION_LENGTH",
    "PACK_KEY_START",
    "PACK_KEY_LENGTH",
    "PACK_KEY_BOUNDS",
    "PACK_KEY_NOT_UTF8",
    "PACK_KEY_NOT_ASCENDING",
    "PACK_EMPTY",
    "PACK_CELL_SHIFT",
    "PACK_CELL_COUNT",
    "PACK_CELL_FIRST",
    "CELL_TOTAL",
    "EXTENSION_TRUNCATED",
    "EXTENSION_REQUIRED",
    "NO_PACK",
    "OUTSIDE_PACK",
    "WRONG_TREE",
    "PROJECTION",
    "V2_NOT_V2",
    "V2_VERSION",
    "V2_LAYOUT",
    "V2_COUNTS",
    "V2_KEYS",
    "V2_KEY_NUMBER",
    "V2_EMPTY_RANGE",
    "UNKNOWN_PACK",
    "EMPTY_PACK",
    "CELL_COUNT",
    "FILE_PAST_PACK",
    "NOT_A_DIRECTORY",
    "NOT_FOUND",
]
"""The name of each refusal, by its value."""


struct TstreeError(Copyable, Movable, Writable):
    """The error every call of the package raises: `refusal` is the rule
    broken; `index` the number of the line (from 1), entry, key, range, pack
    or section (from 0), or extension byte, it is about, -1 when it is about
    none; and it writes `message`."""

    var refusal: TstreeRefusal
    var index: Int
    var message: String

    def __init__(
        out self, refusal: TstreeRefusal, index: Int, var message: String
    ):
        self.refusal = refusal
        self.index = index
        self.message = message^

    def unsupported(self) -> Bool:
        """Whether the bytes are a list this release does not read, rather
        than a wrong one: a version 1 or 2 list where an L2 list is read, a
        missing sidecar, an unknown L2 version or cell digest
        (tierstore's `ListVersionUnsupported`)."""
        var v = self.refusal._value
        return v >= TstreeRefusal.V1_LIST._value and v <= (
            TstreeRefusal.UNKNOWN_CELL_DIGEST._value
        )

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)
