# =============================================================================
# definitions -- the definitions a Zig source file makes, read from its syntax.
# =============================================================================
#
# The API only: zig_definitions finds no definition yet.

comptime SCIP_ZIG_PATH: String = "ScipZigError.PATH"
"""The token a refused relative path begins with."""

comptime SCIP_ZIG_SCHEME: String = "scip-zig"
"""The scheme of every symbol the indexer writes."""

# The kinds of definition.
comptime ZIG_FN: Int = 1
comptime ZIG_STRUCT: Int = 2
comptime ZIG_ENUM: Int = 3
comptime ZIG_UNION: Int = 4
comptime ZIG_OPAQUE: Int = 5
comptime ZIG_ERROR_SET: Int = 6
comptime ZIG_CONST: Int = 7
comptime ZIG_VAR: Int = 8
comptime ZIG_TEST: Int = 9
comptime ZIG_USINGNAMESPACE: Int = 10
comptime ZIG_FIELD: Int = 11
comptime ZIG_ENUM_MEMBER: Int = 12
comptime ZIG_ERROR_NAME: Int = 13


def zig_kind_name(kind: Int) -> String:
    """The word for a `ZIG_*` kind, as the Zig grammar spells it; `?` for a
    number that is no kind."""
    if kind == ZIG_FN:
        return "fn"
    if kind == ZIG_STRUCT:
        return "struct"
    if kind == ZIG_ENUM:
        return "enum"
    if kind == ZIG_UNION:
        return "union"
    if kind == ZIG_OPAQUE:
        return "opaque"
    if kind == ZIG_ERROR_SET:
        return "error set"
    if kind == ZIG_CONST:
        return "const"
    if kind == ZIG_VAR:
        return "var"
    if kind == ZIG_TEST:
        return "test"
    if kind == ZIG_USINGNAMESPACE:
        return "usingnamespace"
    if kind == ZIG_FIELD:
        return "field"
    if kind == ZIG_ENUM_MEMBER:
        return "enum member"
    if kind == ZIG_ERROR_NAME:
        return "error name"
    return "?"


struct ZigDefinition(Copyable, Movable):
    """One definition of a Zig source file.

    Fields:
        name: The name as written (a quoted name `@"x y"` is `x y`, its
            escapes left as written); a tuple field's position; a named
            test's name without its quotes; empty for an unnamed test and a
            usingnamespace.
        kind: Which `ZIG_*` it is.
        is_pub: Whether another file can reach it through its container.
        symbol: Its SCIP symbol id.
        enclosing_symbol: The symbol id of the definition it is nested in;
            empty at the top of the file.
        range: The SCIP range of its name (`[line, start, end]`, 0-based,
            UTF-8 bytes from the line start); for an unnamed test, a
            usingnamespace and a tuple field, of its first keyword or token.
        enclosing_range: The SCIP range of the whole definition, from its
            first keyword (after any doc comment) to its last token.
        signature: Its head as written, without its value or body, the
            spacing between tokens made one space: `pub fn add(a: i32, b:
            i32) i32`, `pub const Point = struct`, `x: f32`.
        documentation: Its doc comment (`///` lines without the slashes and
            one space), lines joined by a newline; empty when it has none.
    """

    var name: String
    var kind: Int
    var is_pub: Bool
    var symbol: String
    var enclosing_symbol: String
    var range: List[Int32]
    var enclosing_range: List[Int32]
    var signature: String
    var documentation: String

    def __init__(out self):
        """A definition with every field empty."""
        self.name = String()
        self.kind = 0
        self.is_pub = False
        self.symbol = String()
        self.enclosing_symbol = String()
        self.range = List[Int32]()
        self.enclosing_range = List[Int32]()
        self.signature = String()
        self.documentation = String()


def zig_definitions(
    relative_path: String, source: String, manager: String = String(), package_name: String = String()
) raises -> List[ZigDefinition]:
    """The definitions of the Zig file at `relative_path` whose text is
    `source`: none yet."""
    return List[ZigDefinition]()
