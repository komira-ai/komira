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
from .scopes import _R_BLOCK, _R_CONTAINER, _R_FILE, _Scopes, _is_decl_kind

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


# ---- targets ------------------------------------------------------------------

comptime _T_SCOPE: Int = 1
comptime _T_UNRESOLVED: Int = 2


@fieldwise_init
struct _Target(Copyable, Movable, ImplicitlyCopyable):
    """What an expression stands for: the members of `symbol` in file `file`
    (`symbol` empty for the file itself), or unresolved for `reason`."""

    var kind: Int
    var file: Int
    var symbol: String
    var reason: Int


def _unresolved(reason: Int) -> _Target:
    return _Target(_T_UNRESOLVED, -1, String(), reason)


# What a name resolves to.
comptime _N_DEF: Int = 1
comptime _N_BINDING: Int = 2
comptime _N_PRIMITIVE: Int = 3
comptime _N_UNRESOLVED: Int = 4


@fieldwise_init
struct _Resolution(Copyable, Movable, ImplicitlyCopyable):
    """A name's resolution: definition `index` of file `file`, binding
    `index` of region `region`, a primitive, or unresolved for `reason`."""

    var kind: Int
    var file: Int
    var region: Int
    var index: Int
    var reason: Int


def _resolution_of(t: _Target) -> _Resolution:
    """A member of an unresolved target: unresolved for its reason."""
    return _Resolution(_N_UNRESOLVED, -1, -1, -1, t.reason)


struct _File(Copyable, Movable):
    var path: String
    var p: _Parser
    var s: _Scopes
    var children: Dict[String, List[Int]]
    var def_state: List[Int]
    var def_target: List[_Target]

    def __init__(out self, var path: String, var p: _Parser) raises:
        var children = Dict[String, List[Int]]()
        for d in range(len(p.defs)):
            var e = p.defs[d].enclosing_symbol
            if e not in children:
                children[e] = List[Int]()
            children[e].append(d)
        self.s = _Scopes(p)
        self.path = path^
        self.children = children^
        self.def_state = List[Int](length=len(p.defs), fill=0)
        self.def_target = List[_Target](length=len(p.defs), fill=_unresolved(ZIG_UNRESOLVED_UNDECLARED))
        self.p = p^


def _is_container_kind(kind: Int) -> Bool:
    return (
        kind == ZIG_STRUCT
        or kind == ZIG_ENUM
        or kind == ZIG_UNION
        or kind == ZIG_OPAQUE
        or kind == ZIG_ERROR_SET
    )


def _import_path(importer: String, spec: String) -> String:
    """The path of `spec` from the directory of `importer`; empty when it
    climbs above the root."""
    var parts = List[String]()
    var dirs = importer.split("/")
    for i in range(len(dirs) - 1):
        parts.append(String(dirs[i]))
    var steps = spec.split("/")
    for i in range(len(steps)):
        var s = String(steps[i])
        if s == "" or s == ".":
            continue
        if s == "..":
            if len(parts) == 0:
                return String()
            _ = parts.pop()
            continue
        parts.append(s)
    var out = String()
    for i in range(len(parts)):
        if i > 0:
            out += "/"
        out += parts[i]
    return out^


struct _Workspace:
    var files: List[_File]
    var by_path: Dict[String, Int]
    var primitives: List[String]
    var depth: Int

    def __init__(out self):
        self.files = List[_File]()
        self.by_path = Dict[String, Int]()
        self.primitives = materialize[_PRIMITIVES]()
        self.depth = 0

    # ---- tokens --------------------------------------------------------------

    def _is_primitive(self, name: String) -> Bool:
        if name.byte_length() >= 2 and (name.startswith("u") or name.startswith("i")):
            var digits = True
            var b = name.as_bytes()
            for k in range(1, len(b)):
                if Int(b[k]) < 0x30 or Int(b[k]) > 0x39:
                    digits = False
            if digits:
                return True
        for k in range(len(self.primitives)):
            if self.primitives[k] == name:
                return True
        return False

    def _ends_expression(self, f: Int, i: Int) -> Bool:
        """Whether token `i` can end an operand: a name, a string or
        character literal, `)`, `]`, `.?` or `.*`."""
        ref p = self.files[f].p
        var k = p._kind(i)
        return (
            p._is_name(i)
            or k == _TK_STRING
            or k == _TK_CHAR
            or p._punct(i, ")")
            or p._punct(i, "]")
            or p._punct(i, ".?")
            or p._punct(i, ".*")
        )

    def _operand_ends(self, f: Int, i: Int) -> Bool:
        """Whether an operand ends at token `i`, before a `.`: it can end
        one, and it is neither the `)` of a head (`if (c) .a`) nor the label
        of a `break :blk` or `continue :blk`."""
        ref p = self.files[f].p
        if not self._ends_expression(f, i):
            return False
        if p._punct(i, ")") and p._kind(p.partner[i] - 1) == _TK_KEYWORD:
            return False
        return not (p._punct(i - 1, ":") and (p._kw(i - 2, "break") or p._kw(i - 2, "continue")))

    def _is_chain(self, f: Int, a: Int, b: Int) -> Bool:
        """Whether tokens `[a, b)` are one operand: a name or a builtin call,
        then any members, calls, indexes, `.?` and `.*`."""
        ref p = self.files[f].p
        var k = a
        if p._is_name(k):
            k += 1
        elif p._kind(k) == _TK_BUILTIN and p._punct(k + 1, "("):
            k = p.partner[k + 1] + 1
        else:
            return False
        while k < b:
            if p._punct(k, ".") and p._is_name(k + 1):
                k += 2
            elif p._punct(k, "(") or p._punct(k, "["):
                k = p.partner[k] + 1
            elif p._punct(k, ".?") or p._punct(k, ".*"):
                k += 1
            else:
                return False
        return k == b

    def _typed_init(self, f: Int, o: Int) -> Bool:
        """Whether the `{` at token `o` begins `T{...}`: a name or a call
        before it, and it is no body and no block of a statement."""
        ref p = self.files[f].p
        if o in p.containers or o in p.bodies:
            return False
        if p._is_name(o - 1):
            return True
        if not p._punct(o - 1, ")"):
            return False
        return self._ends_expression(f, p.partner[o - 1] - 1)

    # ---- targets -------------------------------------------------------------

    def target_at(mut self, f: Int, i: Int) raises -> _Target:
        """What the operand that ends at token `i` stands for."""
        if self.depth >= _MAX_DEPTH:
            return _unresolved(ZIG_UNRESOLVED_UNDECLARED)
        self.depth += 1
        try:
            return self._target_at(f, i)
        finally:
            self.depth -= 1

    def _target_at(mut self, f: Int, i: Int) raises -> _Target:
        if self.files[f].p._is_name(i):
            var r = self.resolve(f, i)
            if r.kind == _N_DEF:
                return self.def_target(r.file, r.index)
            if r.kind == _N_BINDING:
                return self.binding_target(f, r.region, r.index)
            if r.kind == _N_PRIMITIVE:
                if self.files[f].p._name(i) == "type":
                    return _unresolved(ZIG_UNRESOLVED_COMPTIME)
                return _unresolved(ZIG_UNRESOLVED_VALUE)
            return _unresolved(r.reason)
        if self.files[f].p._punct(i, ")"):
            var o = self.files[f].p.partner[i]
            var c = o - 1
            if self.files[f].p._kind(c) == _TK_BUILTIN:
                var builtin = self.files[f].p._text(c)
                if builtin == "@import":
                    return self.import_target(f, o)
                if builtin == "@This":
                    return self.this_target(f, c)
                return _unresolved(ZIG_UNRESOLVED_COMPTIME)
            if self._ends_expression(f, c):
                return self.call_target(f, c)
            return _unresolved(ZIG_UNRESOLVED_VALUE)
        if self.files[f].p._punct(i, ".?") or self.files[f].p._punct(i, ".*"):
            return self.target_at(f, i - 1)
        return _unresolved(ZIG_UNRESOLVED_VALUE)

    def import_target(self, f: Int, open: Int) raises -> _Target:
        """The file `@import(` at token `open` names, or external."""
        ref p = self.files[f].p
        if p._kind(open + 1) != _TK_STRING or not p._punct(open + 2, ")"):
            return _unresolved(ZIG_UNRESOLVED_EXTERNAL)
        var t = p.toks[open + 1]
        var spec = _byte_text(p.src.as_bytes(), t.start + 1, t.end - 1)
        if not spec.endswith(".zig"):
            return _unresolved(ZIG_UNRESOLVED_EXTERNAL)
        var path = _import_path(self.files[f].path, spec)
        if path not in self.by_path:
            return _unresolved(ZIG_UNRESOLVED_EXTERNAL)
        return _Target(_T_SCOPE, self.by_path[path], String(), 0)

    def this_target(self, f: Int, at: Int) -> _Target:
        """The container (or file) whose braces hold token `at`."""
        ref s = self.files[f].s
        var r = s.region_of[at]
        while s.regions[r].kind != _R_CONTAINER and s.regions[r].kind != _R_FILE:
            r = s.regions[r].parent
        return _Target(_T_SCOPE, f, s.regions[r].symbol, 0)

    def call_target(mut self, f: Int, callee: Int) raises -> _Target:
        """What the call whose callee ends at token `callee` returns."""
        if not self.files[f].p._is_name(callee):
            return _unresolved(ZIG_UNRESOLVED_COMPTIME)
        var r = self.resolve(f, callee)
        if r.kind == _N_UNRESOLVED:
            return _unresolved(r.reason)
        if r.kind == _N_DEF and self.files[r.file].p.defs[r.index].kind == ZIG_FN:
            return self.return_target(r.file, r.index)
        return _unresolved(ZIG_UNRESOLVED_COMPTIME)

    def return_target(mut self, f: Int, d: Int) raises -> _Target:
        """What a call of function `d` of file `f` returns: its return type,
        past any `align`, `addrspace`, `linksection` or `callconv` and any
        error set before `!`."""
        ref p = self.files[f].p
        var a = p.syntax[d].type_start
        var b = p.syntax[d].type_end
        while (
            a < b
            and p._punct(a + 1, "(")
            and (p._kw(a, "align") or p._kw(a, "addrspace") or p._kw(a, "linksection") or p._kw(a, "callconv"))
        ):
            a = p.partner[a + 1] + 1
        var k = a
        while k < b:
            if p._punct(k, "!"):
                a = k + 1
            k = p._skip(k)
        return self.type_target(f, a, b)

    def type_target(mut self, f: Int, a: Int, b: Int) raises -> _Target:
        """What a value of the type `[a, b)` stands for, through `*`, `?`,
        `const`, `volatile`, `allowzero`, `align(...)`, `addrspace(...)`."""
        var k = a
        while k < b:
            ref p = self.files[f].p
            if (
                p._punct(k, "*")
                or p._punct(k, "?")
                or p._kw(k, "const")
                or p._kw(k, "volatile")
                or p._kw(k, "allowzero")
            ):
                k += 1
            elif (p._kw(k, "align") or p._kw(k, "addrspace")) and p._punct(k + 1, "("):
                k = p.partner[k + 1] + 1
            else:
                break
        if k < b and self.files[f].p._kw(k, "anytype"):
            return _unresolved(ZIG_UNRESOLVED_COMPTIME)
        if k >= b or not self._is_chain(f, k, b):
            return _unresolved(ZIG_UNRESOLVED_VALUE)
        return self.target_at(f, b - 1)

    def value_target(mut self, f: Int, a: Int, b: Int, container_const: Bool) raises -> _Target:
        """What the value `[a, b)` of a const or var stands for."""
        var k = a
        if self.files[f].p._kw(k, "try"):
            k += 1
        if k < b and self._is_chain(f, k, b):
            return self.target_at(f, b - 1)
        if b - 1 > k and self.files[f].p._punct(b - 1, "}"):
            var o = self.files[f].p.partner[b - 1]
            if o > k and self._typed_init(f, o) and self._is_chain(f, k, o):
                return self.target_at(f, o - 1)
        if container_const:
            return _unresolved(ZIG_UNRESOLVED_COMPTIME)
        return _unresolved(ZIG_UNRESOLVED_VALUE)

    def def_target(mut self, f: Int, d: Int) raises -> _Target:
        """What definition `d` of file `f` stands for, once."""
        if self.files[f].def_state[d] == 2:
            return self.files[f].def_target[d]
        if self.files[f].def_state[d] == 1:
            return _unresolved(ZIG_UNRESOLVED_UNDECLARED)
        self.files[f].def_state[d] = 1
        var t = self._def_target(f, d)
        self.files[f].def_target[d] = t
        self.files[f].def_state[d] = 2
        return t^

    def _def_target(mut self, f: Int, d: Int) raises -> _Target:
        var kind = self.files[f].p.defs[d].kind
        if _is_container_kind(kind):
            return _Target(_T_SCOPE, f, self.files[f].p.defs[d].symbol, 0)
        if kind != ZIG_CONST and kind != ZIG_VAR and kind != ZIG_FIELD:
            return _unresolved(ZIG_UNRESOLVED_VALUE)
        var syn = self.files[f].p.syntax[d]
        if syn.type_end > syn.type_start:
            return self.type_target(f, syn.type_start, syn.type_end)
        if syn.value_start >= 0:
            ref s = self.files[f].s
            var container_const = kind == ZIG_CONST and s.regions[s.region_of[syn.name_tok]].kind != _R_BLOCK
            return self.value_target(f, syn.value_start, syn.value_end, container_const)
        return _unresolved(ZIG_UNRESOLVED_VALUE)

    def binding_target(mut self, f: Int, r: Int, b: Int) raises -> _Target:
        """What binding `b` of region `r` of file `f` stands for."""
        var bd = self.files[f].s.regions[r].bindings[b]
        if bd.type_end > bd.type_start:
            return self.type_target(f, bd.type_start, bd.type_end)
        if bd.value_start >= 0:
            return self.value_target(f, bd.value_start, bd.value_end, False)
        return _unresolved(ZIG_UNRESOLVED_VALUE)

    # ---- names ---------------------------------------------------------------

    def member(self, t: _Target, name: String) raises -> _Resolution:
        """Member `name` of what `t` stands for: any definition directly in
        it but a test block or a usingnamespace."""
        if t.kind != _T_SCOPE:
            return _resolution_of(t)
        ref file = self.files[t.file]
        if t.symbol in file.children:
            ref kids = file.children[t.symbol]
            for k in range(len(kids)):
                ref d = file.p.defs[kids[k]]
                if d.name == name and d.kind != ZIG_TEST and d.kind != ZIG_USINGNAMESPACE:
                    return _Resolution(_N_DEF, t.file, -1, kids[k], 0)
        return _Resolution(_N_UNRESOLVED, -1, -1, -1, ZIG_UNRESOLVED_UNDECLARED)

    def resolve(mut self, f: Int, i: Int) raises -> _Resolution:
        """What the name at token `i` of file `f` refers to."""
        var name = self.files[f].p._name(i)
        if self.files[f].p._punct(i - 1, "."):
            if i >= 2 and self._operand_ends(f, i - 2):
                return self.member(self.target_at(f, i - 2), name)
            if self.files[f].p._punct(i + 1, "="):
                var at = self.files[f].s.region_of[i]
                var o = self.files[f].s.regions[at].open
                if self.files[f].s.regions[at].kind == _R_BLOCK and self._typed_init(f, o):
                    return self.member(self.target_at(f, o - 1), name)
            return _Resolution(_N_UNRESOLVED, -1, -1, -1, ZIG_UNRESOLVED_INFERRED)
        if name == "_" or self._is_primitive(name):
            return _Resolution(_N_PRIMITIVE, -1, -1, -1, 0)
        ref s = self.files[f].s
        var r = s.region_of[i]
        while r >= 0:
            ref region = s.regions[r]
            for b in range(len(region.bindings)):
                if self.files[f].p._name(region.bindings[b].tok) == name:
                    return _Resolution(_N_BINDING, f, r, b, 0)
            for k in range(len(region.defs)):
                ref d = self.files[f].p.defs[region.defs[k]]
                if d.name == name and _is_decl_kind(d.kind):
                    return _Resolution(_N_DEF, f, -1, region.defs[k], 0)
            r = region.parent
        return _Resolution(_N_UNRESOLVED, -1, -1, -1, ZIG_UNRESOLVED_UNDECLARED)

    def references(mut self, f: Int) raises -> List[ZigReference]:
        """The references of file `f`, in token order."""
        var out = List[ZigReference]()
        for i in range(len(self.files[f].p.toks)):
            if not self.files[f].p._is_name(i) or self.files[f].s.not_ref[i]:
                continue
            var r = self.resolve(f, i)
            if r.kind == _N_PRIMITIVE or r.kind == _N_BINDING:
                continue
            var t = self.files[f].p.toks[i]
            var range = self.files[f].p._range(t.start, t.end)
            if r.kind == _N_DEF:
                out.append(ZigReference(self.files[f].p._name(i), self.files[r.file].p.defs[r.index].symbol, 0, range^))
            else:
                out.append(ZigReference(self.files[f].p._name(i), String(), r.reason, range^))
        return out^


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
    var ws = _Workspace()
    for i in range(len(sources)):
        ref src = sources[i]
        if src.relative_path in ws.by_path:
            raise Error(SCIP_ZIG_PATH + ": `" + src.relative_path + "` is given twice")
        try:
            var p = _parse_zig(src.relative_path, src.text, manager, package_name)
            ws.files.append(_File(src.relative_path, p^))
        except e:
            raise Error(String(e) + " (in " + src.relative_path + ")")
        ws.by_path[src.relative_path] = i
    var out = List[ZigFileIndex]()
    for i in range(len(ws.files)):
        var index = ZigFileIndex(ws.files[i].path, ws.files[i].p.defs.copy())
        index.references = ws.references(i)
        out.append(index^)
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
