# =============================================================================
# document -- a Zig file's definitions as a SCIP document.
# =============================================================================
#
# One occurrence and one SymbolInformation per definition, in the order of
# zig_definitions. An occurrence is the definition's name with the role
# SCIP_ROLE_DEFINITION, and SCIP_ROLE_TEST too for a test block; its
# enclosing range is the whole definition. A SymbolInformation has the
# symbol, the SCIP kind of the definition, the name as its display name, the
# enclosing symbol, and as documentation the signature in a `zig` code block
# (so `pub` shows there) followed by the doc comment when there is one. The
# document's language is `zig` and its positions are UTF-8 bytes from the
# line start.

from kg_scip import (
    SCIP_ROLE_DEFINITION,
    SCIP_ROLE_TEST,
    ScipDocument,
    ScipOccurrence,
    ScipSymbolInformation,
)

from .definitions import (
    ZIG_CONST,
    ZIG_ENUM,
    ZIG_ENUM_MEMBER,
    ZIG_ERROR_NAME,
    ZIG_ERROR_SET,
    ZIG_FIELD,
    ZIG_FN,
    ZIG_OPAQUE,
    ZIG_STRUCT,
    ZIG_TEST,
    ZIG_UNION,
    ZIG_USINGNAMESPACE,
    ZIG_VAR,
    ZigDefinition,
    zig_definitions,
)

comptime ZIG_LANGUAGE_VERSION: String = "0.12.0"
"""The Zig release whose grammar the indexer reads: the default `zig` that
buildrules pins (`rules/pins/hosts.bzl`)."""

comptime SCIP_ZIG_INDEXER: String = "scip-zig"
"""The indexer's id, for a stored file index's key."""

comptime SCIP_ZIG_INDEXER_VERSION: String = "0.2.0"
"""The indexer's version: it changes whenever what it writes for some text
does (0.2.0: references, from index_zig_files)."""

comptime SCIP_POSITION_UTF8: Int32 = 1
"""The position encoding `UTF8CodeUnitOffsetFromLineStart` of scip.proto."""

# scip.proto's SymbolInformation.Kind values the indexer writes.
comptime SCIP_KIND_CONSTANT: Int32 = 8
comptime SCIP_KIND_ENUM: Int32 = 11
comptime SCIP_KIND_ENUM_MEMBER: Int32 = 12
comptime SCIP_KIND_FIELD: Int32 = 15
comptime SCIP_KIND_FUNCTION: Int32 = 17
comptime SCIP_KIND_NAMESPACE: Int32 = 30
comptime SCIP_KIND_STRUCT: Int32 = 49
comptime SCIP_KIND_TYPE: Int32 = 54
comptime SCIP_KIND_UNION: Int32 = 59
comptime SCIP_KIND_VARIABLE: Int32 = 61
comptime SCIP_KIND_ERROR: Int32 = 63


def scip_kind_of(kind: Int) -> Int32:
    """The SCIP kind of a `ZIG_*` kind: a function and a test block are
    Function, an opaque type Type, an error set Error, a usingnamespace
    Namespace, an enum member and an error name EnumMember, and each other
    kind its namesake; 0 (unspecified) for a number that is no kind."""
    if kind == ZIG_FN or kind == ZIG_TEST:
        return SCIP_KIND_FUNCTION
    if kind == ZIG_STRUCT:
        return SCIP_KIND_STRUCT
    if kind == ZIG_ENUM:
        return SCIP_KIND_ENUM
    if kind == ZIG_UNION:
        return SCIP_KIND_UNION
    if kind == ZIG_OPAQUE:
        return SCIP_KIND_TYPE
    if kind == ZIG_ERROR_SET:
        return SCIP_KIND_ERROR
    if kind == ZIG_CONST:
        return SCIP_KIND_CONSTANT
    if kind == ZIG_VAR:
        return SCIP_KIND_VARIABLE
    if kind == ZIG_USINGNAMESPACE:
        return SCIP_KIND_NAMESPACE
    if kind == ZIG_FIELD:
        return SCIP_KIND_FIELD
    if kind == ZIG_ENUM_MEMBER or kind == ZIG_ERROR_NAME:
        return SCIP_KIND_ENUM_MEMBER
    return 0


def index_zig_file(
    relative_path: String, source: String, manager: String = String(), package_name: String = String()
) raises -> ScipDocument:
    """The SCIP document of the Zig file at `relative_path` whose text is
    `source`.

    Raises:
        What zig_definitions raises.
    """
    return _definitions_document(relative_path, zig_definitions(relative_path, source, manager, package_name))


def _definitions_document(relative_path: String, defs: List[ZigDefinition]) -> ScipDocument:
    """The SCIP document holding the definitions `defs` of the file at
    `relative_path`, as index_zig_file writes it."""
    var doc = ScipDocument(relative_path, "zig")
    doc.position_encoding = SCIP_POSITION_UTF8
    for i in range(len(defs)):
        ref d = defs[i]
        var roles = SCIP_ROLE_DEFINITION
        if d.kind == ZIG_TEST:
            roles |= SCIP_ROLE_TEST
        var occ = ScipOccurrence(d.range.copy(), d.symbol, roles)
        occ.enclosing_range = d.enclosing_range.copy()
        doc.occurrences.append(occ^)
        var info = ScipSymbolInformation(d.symbol, scip_kind_of(d.kind), d.name)
        info.enclosing_symbol = d.enclosing_symbol
        info.documentation.append("```zig\n" + d.signature + "\n```")
        if d.documentation.byte_length() > 0:
            info.documentation.append(d.documentation)
        doc.symbols.append(info^)
    return doc^
