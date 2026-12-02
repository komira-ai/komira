# =============================================================================
# index -- a set of `.proto` files to one SCIP document each.
# =============================================================================
#
# The interface only: `index_proto_files` indexes nothing yet.

from kg_scip import ScipDocument

comptime SCIP_PROTO_SCHEME: String = "scip-proto"
"""The scheme of every symbol this indexer writes."""

comptime SCIP_PROTO_LANGUAGE: String = "Protobuf"
"""The language of every document, as SCIP's `Language` enum spells it."""

comptime SCIP_PROTO_POSITION_ENCODING: Int32 = 1
"""`UTF8CodeUnitOffsetFromLineStart`: a range's characters are UTF-8 byte
offsets from the start of the line."""

comptime SCIP_PROTO_INPUT: String = "ScipProtoError.INPUT"
"""The token a refusal of the set of files (not of one file's text) begins
with."""

# Why a type name is unresolved.
comptime PROTO_UNRESOLVED_NOT_FOUND: Int = 1
"""No file given defines the name."""
comptime PROTO_UNRESOLVED_NOT_IMPORTED: Int = 2
"""A file given defines it, but the name's file does not import that file
(directly, or through `import public`)."""
comptime PROTO_UNRESOLVED_NOT_A_TYPE: Int = 3
"""It names a field, an enum value, a service, a method or a package."""

@fieldwise_init
struct ProtoSource(Copyable, Movable):
    """One `.proto` file to index.

    Fields:
        path: The path other files import it by, which is also its
            document's `relative_path`.
        text: Its text.
    """

    var path: String
    var text: String


@fieldwise_init
struct ProtoUnresolved(Copyable, Movable):
    """A type name that resolves to no message or enum.

    Fields:
        path: The file it is in.
        range: Its range.
        name: The name as written.
        reason: Which `PROTO_UNRESOLVED_*` it is.
    """

    var path: String
    var range: List[Int32]
    var name: String
    var reason: Int


@fieldwise_init
struct ProtoMissingImport(Copyable, Movable):
    """An import of a path that is not among the files given.

    Fields:
        path: The importing file.
        import_path: The imported path.
        range: The range of the imported path's string.
    """

    var path: String
    var import_path: String
    var range: List[Int32]


struct ProtoIndex(Movable):
    """The index of a set of `.proto` files.

    Fields:
        documents: One document per file, in the order the files were
            given: the definitions' occurrences (in the order they start),
            then the resolved type names' (in the order they are written),
            then one `SymbolInformation` per symbol the file defines.
        unresolved: The unresolved type names, file by file in order.
        missing_imports: The missing imports, file by file in order.
    """

    var documents: List[ScipDocument]
    var unresolved: List[ProtoUnresolved]
    var missing_imports: List[ProtoMissingImport]

    def __init__(out self):
        self.documents = List[ScipDocument]()
        self.unresolved = List[ProtoUnresolved]()
        self.missing_imports = List[ProtoMissingImport]()



def index_proto_files(sources: List[ProtoSource]) raises -> ProtoIndex:
    """The SCIP documents of `sources` (not written yet: an empty index)."""
    return ProtoIndex()
