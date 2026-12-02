# =============================================================================
# references -- the uses of names in a set of Zig files, resolved to the
#   definitions the files make or marked unresolved with the reason.
# =============================================================================
#
# Every name token of a file that is not a definition's name, a binding's
# name or a label is a use. A use of a binding (a parameter, a local that is
# not a container, a payload) is no reference, and neither is a primitive
# (`u8`, `type`, `true`, ...) or the discard `_`. Every other use is one
# reference, resolved to the symbol of one definition of the files or
# unresolved with a ZIG_UNRESOLVED_* reason:
#
#   a bare name      the innermost scope that declares it (scopes.mojo); a
#                    container's fields are no bare names
#   `X.name`         a member of what `X` stands for: a container, a file,
#                    or what a constant, variable, parameter or field of a
#                    container's type stands for
#   `T{ .name = }`   a field of `T`
#   `.name`          inferred: the compiler gives it from the result type,
#                    and `error.Name` from the global error set (also
#                    after `if (c)` and `break :label`)
#
# What an expression stands for is read from its syntax alone:
#
#   `@import("p.zig")`  the file at `p.zig` from the importing file's
#                       directory, when it is one of the files; any other
#                       import (`std`, a module) is external
#   `@This()`           the container (or file) whose braces hold it
#   a container         itself
#   a const or var      its declared type when it has one, else its value:
#                       a chain of names, members, calls, indexes, `.?` and
#                       `.*` (after an optional `try`), or `T{...}`;
#                       another value is comptime for a container-level
#                       const and a value otherwise
#   a field, param      its declared type, through `*`, `?`, `const`, ...;
#                       `type` and `anytype` are comptime
#   a call `f(...)`     the return type of the function `f` names, past its
#                       error set; a function returning `type` is comptime,
#                       and so is the call of anything else
#   `x.?`, `x.*`        what `x` stands for
#
# The reasons, in the order they are tried:
#
#   comptime    a member of what only evaluating the code gives: the result
#               of a call of a function returning `type` (a generic type)
#               or of anything that is not a known function, a builtin
#               other than @import and @This, a `type` or `anytype`
#               parameter, a container-level const whose value is no chain
#   value       a member of a runtime value whose type is not a container
#               the files declare by name (a slice, an array, a literal, a
#               payload, a function, an enum member)
#   inferred    `.name` with no `T{` before it, and `error.Name`
#   external    reached through an import of a file that is not among the
#               files, or of a module (`std`)
#   undeclared  a name no scope declares, or a member its container does not
#               declare (it may come from a usingnamespace)
#
# A member of an unresolved name is unresolved for the same reason.

from kg_scip import (
    ScipDocument,
    ScipOccurrence,
    ScipSymbol,
    ScipSymbolInformation,
    format_symbol_id,
)

from .definitions import (
    SCIP_ZIG_PATH,
    ZIG_CONST,
    ZIG_ENUM,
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
    _Parser,
    _parse_zig,
)
from .document import _definitions_document
from .lexer import _TK_BUILTIN, _TK_CHAR, _TK_KEYWORD, _TK_STRING, _byte_text

comptime ZIG_UNRESOLVED_COMPTIME: Int = 1
"""Unresolved: a member of what only evaluating the code gives."""
comptime ZIG_UNRESOLVED_VALUE: Int = 2
"""Unresolved: a member of a value whose type is no container by name."""
comptime ZIG_UNRESOLVED_INFERRED: Int = 3
"""Unresolved: `.name` or `error.Name`, given by the type the compiler infers."""
comptime ZIG_UNRESOLVED_EXTERNAL: Int = 4
"""Unresolved: reached through an import of a file or module not indexed."""
comptime ZIG_UNRESOLVED_UNDECLARED: Int = 5
"""Unresolved: no scope or container of the files declares the name."""

comptime _REASONS: Int = 5

# How deep one resolution may recurse; deeper is a cycle (`const a = b;
# const b = a;`, which Zig refuses) and is undeclared.
comptime _MAX_DEPTH: Int = 256

# The primitive names of Zig: types and values no file declares.
comptime _PRIMITIVES: List[String] = [
    "anyerror",
    "anyopaque",
    "bool",
    "c_char",
    "c_int",
    "c_long",
    "c_longdouble",
    "c_longlong",
    "c_short",
    "c_uint",
    "c_ulong",
    "c_ulonglong",
    "c_ushort",
    "comptime_float",
    "comptime_int",
    "f128",
    "f16",
    "f32",
    "f64",
    "f80",
    "false",
    "isize",
    "noreturn",
    "null",
    "true",
    "type",
    "undefined",
    "usize",
    "void",
]


def zig_unresolved_name(reason: Int) -> String:
    """The word for a `ZIG_UNRESOLVED_*` reason; `?` for a number that is
    none."""
    if reason == ZIG_UNRESOLVED_COMPTIME:
        return "comptime"
    if reason == ZIG_UNRESOLVED_VALUE:
        return "value"
    if reason == ZIG_UNRESOLVED_INFERRED:
        return "inferred"
    if reason == ZIG_UNRESOLVED_EXTERNAL:
        return "external"
    if reason == ZIG_UNRESOLVED_UNDECLARED:
        return "undeclared"
    return "?"


@fieldwise_init
struct ZigSource(Copyable, Movable):
    """One Zig file to index.

    Fields:
        relative_path: Its path from the root of the files, `/`-separated.
        text: Its source text.
    """

    var relative_path: String
    var text: String


struct ZigReference(Copyable, Movable):
    """One use of a name that refers to a definition.

    Fields:
        name: The name as written (a quoted name without `@"` and `"`).
        symbol: The symbol id of the definition it refers to; empty when it
            is unresolved.
        unresolved: 0 when resolved, else the `ZIG_UNRESOLVED_*` reason.
        range: The SCIP range of the name (`[line, start, end]`, 0-based,
            UTF-8 bytes from the line start).
    """

    var name: String
    var symbol: String
    var unresolved: Int
    var range: List[Int32]

    def __init__(out self, var name: String, var symbol: String, unresolved: Int, var range: List[Int32]):
        """A reference; `symbol` empty and `unresolved` a reason, or `symbol`
        set and `unresolved` 0."""
        self.name = name^
        self.symbol = symbol^
        self.unresolved = unresolved
        self.range = range^


struct ZigFileIndex(Copyable, Movable):
    """The definitions and references of one file of a set.

    Fields:
        relative_path: The file's path, as given.
        definitions: Its definitions, as zig_definitions gives them.
        references: Its references, in the order their names appear.
    """

    var relative_path: String
    var definitions: List[ZigDefinition]
    var references: List[ZigReference]

    def __init__(out self, var relative_path: String, var definitions: List[ZigDefinition]):
        """A file with its definitions and no references yet."""
        self.relative_path = relative_path^
        self.definitions = definitions^
        self.references = List[ZigReference]()

    def resolved_count(self) -> Int:
        """How many references resolve to a definition."""
        var n = 0
        for i in range(len(self.references)):
            if self.references[i].unresolved == 0:
                n += 1
        return n

    def unresolved_count(self, reason: Int = 0) -> Int:
        """How many references are unresolved; with `reason`, how many for
        that reason."""
        var n = 0
        for i in range(len(self.references)):
            var u = self.references[i].unresolved
            if u != 0 and (reason == 0 or u == reason):
                n += 1
        return n


def zig_index_files(
    sources: List[ZigSource], manager: String = String(), package_name: String = String()
) raises -> List[ZigFileIndex]:
    """The definitions and references of each file of `sources`, in the
    order given; a reference resolves to a definition of any of them.

    Raises:
        What zig_definitions raises for a file, followed by ` (in
        <relative_path>)`; an Error beginning SCIP_ZIG_PATH when two files
        have one path.
    """
    var seen = Dict[String, Int]()
    var out = List[ZigFileIndex]()
    for i in range(len(sources)):
        ref src = sources[i]
        if src.relative_path in seen:
            raise Error(SCIP_ZIG_PATH + ": `" + src.relative_path + "` is given twice")
        try:
            var p = _parse_zig(src.relative_path, src.text, manager, package_name)
            out.append(ZigFileIndex(src.relative_path, p.defs.copy()))
        except e:
            raise Error(String(e) + " (in " + src.relative_path + ")")
        seen[src.relative_path] = i
    return out^


def _unresolved_symbol(reason: Int) raises -> String:
    return format_symbol_id(ScipSymbol.local("unresolved_" + zig_unresolved_name(reason)))


def zig_file_document(index: ZigFileIndex) raises -> ScipDocument:
    """The SCIP document of one file of zig_index_files: its definitions as
    index_zig_file writes them, then one occurrence per reference with no
    role. A resolved reference's symbol is its definition's; an unresolved
    one's is the local symbol `local unresolved_<reason>`, and each such
    symbol the file uses has a SymbolInformation whose documentation says
    why."""
    var doc = _definitions_document(index.relative_path, index.definitions)
    var used = List[Bool](length=_REASONS + 1, fill=False)
    for i in range(len(index.references)):
        ref r = index.references[i]
        if r.unresolved == 0:
            doc.occurrences.append(ScipOccurrence(r.range.copy(), r.symbol, 0))
        else:
            doc.occurrences.append(ScipOccurrence(r.range.copy(), _unresolved_symbol(r.unresolved), 0))
            used[r.unresolved] = True
    for reason in range(1, _REASONS + 1):
        if used[reason]:
            var info = ScipSymbolInformation(_unresolved_symbol(reason), 0, "unresolved " + zig_unresolved_name(reason))
            info.documentation.append(_why(reason))
            doc.symbols.append(info^)
    return doc^


def _why(reason: Int) -> String:
    """The documentation of an unresolved reason's local symbol."""
    if reason == ZIG_UNRESOLVED_COMPTIME:
        return (
            "A name only evaluating the code would resolve: a member of a generic type, a builtin's result or a"
            " `type` parameter."
        )
    if reason == ZIG_UNRESOLVED_VALUE:
        return "A member of a value whose type is not a container declared by name."
    if reason == ZIG_UNRESOLVED_INFERRED:
        return "A `.name` or `error.Name` whose container the compiler infers."
    if reason == ZIG_UNRESOLVED_EXTERNAL:
        return "A name reached through an import of a file or module that was not indexed."
    return "A name no scope or container of the indexed files declares."


def _permille(part: Int, whole: Int) -> String:
    """`part / whole` as a percentage with one decimal, rounded down; `-`
    when `whole` is 0."""
    if whole == 0:
        return "-"
    var p = part * 1000 // whole
    return String(p // 10) + "." + String(p % 10) + "%"


def zig_unresolved_report(indexes: List[ZigFileIndex]) -> String:
    """A tab-separated table of each file's references: the header, a row per
    file in the order given, then a row `total`. The columns are the path,
    the references, the resolved, the unresolved, the unresolved share of the
    references, and the unresolved for each reason in ZIG_UNRESOLVED_* order."""
    var out = String("file\treferences\tresolved\tunresolved\tunresolved share")
    for reason in range(1, _REASONS + 1):
        out += "\t" + zig_unresolved_name(reason)
    out += "\n"
    var totals = List[Int](length=_REASONS + 3, fill=0)
    for i in range(len(indexes)):
        ref x = indexes[i]
        var row = List[Int]()
        row.append(len(x.references))
        row.append(x.resolved_count())
        row.append(x.unresolved_count())
        for reason in range(1, _REASONS + 1):
            row.append(x.unresolved_count(reason))
        out += _report_row(x.relative_path, row)
        for k in range(len(row)):
            totals[k] += row[k]
    out += _report_row("total", totals)
    return out^


def _report_row(name: String, row: List[Int]) -> String:
    var out = name + "\t" + String(row[0]) + "\t" + String(row[1]) + "\t" + String(row[2])
    out += "\t" + _permille(row[2], row[0])
    for k in range(3, len(row)):
        out += "\t" + String(row[k])
    return out + "\n"


def index_zig_files(
    sources: List[ZigSource], manager: String = String(), package_name: String = String()
) raises -> List[ScipDocument]:
    """The SCIP document of each file of `sources` (zig_file_document of
    each zig_index_files result).

    Raises:
        What zig_index_files raises.
    """
    var indexes = zig_index_files(sources, manager, package_name)
    var out = List[ScipDocument]()
    for i in range(len(indexes)):
        out.append(zig_file_document(indexes[i]))
    return out^
