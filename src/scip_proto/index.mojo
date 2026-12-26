# =============================================================================
# index -- a set of `.proto` files to one SCIP document each.
# =============================================================================
#
# `index_proto_files` parses every file it is given, resolves each file's
# imports against the paths of the others, and resolves each type name the
# way protoc does, seeing only the definitions of the file itself, of the
# files it imports, and of the files those import with `import public`
# (followed on through further public imports); an edition 2024
# `import option` makes no type visible:
#
#   `.a.B`    is the full name `a.B`;
#   `B`       is looked up from the scope of the name outward (`pkg.Msg.B`,
#             `pkg.B`, `B`), and a definition that is not a message or an
#             enum is passed over;
#   `a.B`     looks `a` up the same way, and at the first scope where `a` is a
#             package, a message, an enum or a service, the name is that
#             scope's `a.B` or nothing (protoc looks no further out).
#
# A type that resolves to a message or an enum is an occurrence of that
# definition's symbol; one that resolves to anything else, to nothing, or
# only to a definition in a file that is not visible from the name's file is
# an unresolved reference, listed with why. An import of a path that is not
# among the files given is a missing import, listed too; it is not an error,
# since a set of files is often indexed without the files it imports from
# elsewhere (the well-known types).
#
# Every symbol is `scip-proto . . . <descriptors>`: the package's
# components as namespaces, then messages, enums and services as types,
# fields and enum values as terms, and methods as methods. A proto full name
# is unique in a build, so the id names the same definition in every file and
# every repository that holds it.

from std.collections import Dict

from kg_scip import (
    SCIP_ROLE_DEFINITION,
    ScipDocument,
    ScipOccurrence,
    ScipRelationship,
    ScipSymbol,
    ScipSymbolInformation,
    format_symbol_id,
)

from .parser import (
    DEF_ENUM,
    DEF_ENUM_VALUE,
    DEF_FIELD,
    DEF_MESSAGE,
    DEF_SERVICE,
    ParsedFile,
    parse_proto,
)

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

# SCIP's `SymbolInformation.Kind` values.
comptime _KIND_ENUM: Int32 = 11
comptime _KIND_ENUM_MEMBER: Int32 = 12
comptime _KIND_FIELD: Int32 = 15
comptime _KIND_INTERFACE: Int32 = 21
comptime _KIND_METHOD: Int32 = 26
comptime _KIND_MESSAGE: Int32 = 28

# What a full name is in the lookup: a definition's kind, or a package.
comptime _PACKAGE: Int = 0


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


@fieldwise_init
struct _Place(Copyable, Movable):
    """Where a full name is defined: a file, and the definition's index in
    it (-1 for a package)."""

    var file: Int
    var definition: Int


@fieldwise_init
struct _Found(Copyable, Movable):
    """What a full name is, as seen from one file: `kind` is a `DEF_*` or
    `_PACKAGE`, -1 when nothing visible has the name; `hidden` is whether a
    file that is not visible has it."""

    var kind: Int
    var file: Int
    var definition: Int
    var hidden: Bool


def _parent(scope: String) -> String:
    var dot = scope.rfind(".").or_else(-1)
    if dot < 0:
        return String()
    return String(scope[byte=0:dot])


def _is_type(kind: Int) -> Bool:
    return kind == DEF_MESSAGE or kind == DEF_ENUM


def _is_aggregate(kind: Int) -> Bool:
    return kind == _PACKAGE or kind == DEF_MESSAGE or kind == DEF_ENUM or kind == DEF_SERVICE


def _scip_kind(kind: Int) -> Int32:
    if kind == DEF_MESSAGE:
        return _KIND_MESSAGE
    if kind == DEF_FIELD:
        return _KIND_FIELD
    if kind == DEF_ENUM:
        return _KIND_ENUM
    if kind == DEF_ENUM_VALUE:
        return _KIND_ENUM_MEMBER
    if kind == DEF_SERVICE:
        return _KIND_INTERFACE
    return _KIND_METHOD


def _add(mut names: Dict[String, List[_Place]], name: String, var place: _Place) raises:
    if name in names:
        names[name].append(place^)
    else:
        var places = List[_Place]()
        places.append(place^)
        names[name] = places^


struct _Linker(Movable):
    var files: List[ParsedFile]
    var paths: List[String]
    # Full name -> every place that defines it, in the order the files were
    # given; a package and each package that holds it, likewise.
    var names: Dict[String, List[_Place]]
    var symbols: List[List[String]]

    def __init__(out self, var files: List[ParsedFile], var paths: List[String]) raises:
        var names = Dict[String, List[_Place]]()
        var symbols = List[List[String]]()
        for f in range(len(files)):
            var ids = List[String]()
            ref defs = files[f].definitions
            for d in range(len(defs)):
                _add(names, defs[d].full_name, _Place(f, d))
                ids.append(format_symbol_id(ScipSymbol(SCIP_PROTO_SCHEME, "", "", defs[d].descriptors.copy())))
            symbols.append(ids^)
            var pkg = files[f].package
            while pkg.byte_length() > 0:
                _add(names, pkg, _Place(f, -1))
                pkg = _parent(pkg)
        self.files = files^
        self.paths = paths^
        self.names = names^
        self.symbols = symbols^

    def find(self, name: String, visible: List[Bool]) raises -> _Found:
        """The first visible definition of `name`, else the package it is."""
        if name not in self.names:
            return _Found(-1, -1, -1, False)
        ref places = self.names[name]
        var hidden = False
        var package_file = -1
        for i in range(len(places)):
            ref p = places[i]
            if not visible[p.file]:
                hidden = True
            elif p.definition >= 0:
                return _Found(self.files[p.file].definitions[p.definition].kind, p.file, p.definition, False)
            elif package_file < 0:
                package_file = p.file
        if package_file >= 0:
            return _Found(_PACKAGE, package_file, -1, False)
        return _Found(-1, -1, -1, hidden)

    def resolve(self, name: String, scope: String, visible: List[Bool]) raises -> Tuple[Int, String]:
        """(0, the symbol) for a name that resolves to a message or an enum,
        else (a `PROTO_UNRESOLVED_*`, "")."""
        var found: _Found
        var hidden = False
        if name.startswith("."):
            found = self.find(String(name[byte = 1 : name.byte_length()]), visible)
            hidden = found.hidden
        else:
            var dot = name.find(".").or_else(-1)
            var first = name if dot < 0 else String(name[byte=0:dot])
            var s = scope
            found = _Found(-1, -1, -1, False)
            var passed_over = False
            while True:
                var at = first if s.byte_length() == 0 else s + "." + first
                var f = self.find(at, visible)
                hidden = hidden or f.hidden
                if f.kind >= 0:
                    if dot >= 0:
                        if _is_aggregate(f.kind):
                            found = self.find(name if s.byte_length() == 0 else s + "." + name, visible)
                            hidden = found.hidden
                            break
                    elif _is_type(f.kind):
                        found = f^
                        break
                    else:
                        passed_over = True
                if s.byte_length() == 0:
                    if found.kind < 0 and passed_over and not hidden:
                        return (PROTO_UNRESOLVED_NOT_A_TYPE, String())
                    break
                s = _parent(s)
        if found.kind < 0:
            if hidden:
                return (PROTO_UNRESOLVED_NOT_IMPORTED, String())
            return (PROTO_UNRESOLVED_NOT_FOUND, String())
        if not _is_type(found.kind):
            return (PROTO_UNRESOLVED_NOT_A_TYPE, String())
        return (0, self.symbols[found.file][found.definition])


def _visible(imports: List[List[Int]], publics: List[List[Int]], f: Int) -> List[Bool]:
    """The files visible from `f`: itself, its imports, and what those
    import publicly, followed through further public imports."""
    var seen = List[Bool](length=len(imports), fill=False)
    seen[f] = True
    var todo = List[Int]()
    for i in range(len(imports[f])):
        var d = imports[f][i]
        if not seen[d]:
            seen[d] = True
            todo.append(d)
    while len(todo) > 0:
        var g = todo.pop()
        for i in range(len(publics[g])):
            var d = publics[g][i]
            if not seen[d]:
                seen[d] = True
                todo.append(d)
    return seen^


def index_proto_files(sources: List[ProtoSource]) raises -> ProtoIndex:
    """The SCIP documents of `sources`, with the type names and imports
    that do not resolve among them.

    Raises:
        An Error beginning `SCIP_PROTO_INPUT` when a path is empty or given
        twice, and one beginning `SCIP_PROTO_SYNTAX` when a file does not
        parse (naming it, the line and the column).
    """
    var by_path = Dict[String, Int]()
    var files = List[ParsedFile]()
    var paths = List[String]()
    for i in range(len(sources)):
        ref src = sources[i]
        if src.path.byte_length() == 0:
            raise Error(SCIP_PROTO_INPUT + ": file " + String(i) + " has an empty path")
        if src.path in by_path:
            raise Error(SCIP_PROTO_INPUT + ": the path " + src.path + " is given twice")
        by_path[src.path] = i
        files.append(parse_proto(src.path, src.text))
        paths.append(src.path)

    var out = ProtoIndex()
    var imports = List[List[Int]]()
    var publics = List[List[Int]]()
    for f in range(len(files)):
        var direct = List[Int]()
        var public = List[Int]()
        ref imps = files[f].imports
        for i in range(len(imps)):
            if imps[i].path in by_path:
                var d = by_path[imps[i].path]
                if imps[i].types:
                    direct.append(d)
                if imps[i].public:
                    public.append(d)
            else:
                out.missing_imports.append(ProtoMissingImport(paths[f], imps[i].path, imps[i].range.copy()))
        imports.append(direct^)
        publics.append(public^)

    var linker = _Linker(files^, paths^)
    for f in range(len(linker.files)):
        var visible = _visible(imports, publics, f)
        ref file = linker.files[f]
        ref ids = linker.symbols[f]
        var doc = ScipDocument(linker.paths[f], SCIP_PROTO_LANGUAGE)
        doc.position_encoding = SCIP_PROTO_POSITION_ENCODING
        for d in range(len(file.definitions)):
            ref def_ = file.definitions[d]
            var occ = ScipOccurrence(def_.range.copy(), ids[d], SCIP_ROLE_DEFINITION)
            occ.enclosing_range = def_.enclosing_range.copy()
            doc.occurrences.append(occ^)
        # The resolved type of each field, for its type_definition
        # relationships.
        var types_of = List[List[String]](length=len(file.definitions), fill=List[String]())
        for r in range(len(file.refs)):
            ref ref_ = file.refs[r]
            var res = linker.resolve(ref_.name, ref_.scope, visible)
            if res[0] != 0:
                out.unresolved.append(ProtoUnresolved(linker.paths[f], ref_.range.copy(), ref_.name, res[0]))
                continue
            doc.occurrences.append(ScipOccurrence(ref_.range.copy(), res[1]))
            if ref_.owner >= 0:
                var have = False
                for k in range(len(types_of[ref_.owner])):
                    if types_of[ref_.owner][k] == res[1]:
                        have = True
                if not have:
                    types_of[ref_.owner].append(res[1])
        var listed = Dict[String, Bool]()
        for d in range(len(file.definitions)):
            if ids[d] in listed:
                continue
            listed[ids[d]] = True
            ref def_ = file.definitions[d]
            var info = ScipSymbolInformation(ids[d], _scip_kind(def_.kind), def_.name)
            if len(def_.doc) > 0:
                var text = def_.doc[0]
                for k in range(1, len(def_.doc)):
                    text += "\n" + def_.doc[k]
                info.documentation.append(text^)
            for k in range(len(types_of[d])):
                info.relationships.append(ScipRelationship(types_of[d][k], is_type_definition=True))
            doc.symbols.append(info^)
        out.documents.append(doc^)
    return out^
