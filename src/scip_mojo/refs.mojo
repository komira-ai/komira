# =============================================================================
# refs -- one file's uses of names, resolved through its library's closure.
# =============================================================================
#
# index_references indexes a file of a workspace (workspace.mojo): its
# definitions, as index_mojo_source writes them, then one reference
# occurrence per symbol each use of a name resolves to, in file order.
#
# A use is a name token that is not a definition, a keyword, `_`, the name
# of a decorator, the name of a keyword argument (`f(x=1)`) or a module path
# or alias in an import statement. A bare name is, in order:
#
#   - `Self`: the innermost struct or trait around the use;
#   - a local whose block holds the use and that is declared before it (the
#     latest such), so a parameter of a nested function shadows an outer
#     local of the same name;
#   - a module-level definition of the file, then a name the file imports
#     (the import is followed, through re-exports, to the definition);
#   - else unresolved: `unbound` (a builtin, say), `external` (imported from
#     a package outside the closure) or `missing` (a module or member the
#     closure does not hold).
#
# An attribute `r.name` is looked up on what `r` resolved to: a member of a
# module, or a member of a struct or trait, when `r` is that type or a value
# whose type is written (`self`, `x: T`, `var x = T(...)`). When the type of
# `r` is not known (a value of no written type, a call, a subscript), or the
# type does not declare `name` (a trait's default, say), the use is a
# possible reference: it is counted, never written as a reference.
#
# The name in `from m import name` is a use too, with the import role.
# =============================================================================

from std.collections import Dict

from kg_scip import SCIP_ROLE_IMPORT, ScipDocument, ScipOccurrence

from .imports import is_import
from .index import (
    SCIP_MOJO_PRECISION_SYNTACTIC,
    SCIP_MOJO_UNRESOLVED_EXTERNAL,
    SCIP_MOJO_UNRESOLVED_MISSING,
    SCIP_MOJO_UNRESOLVED_UNBOUND,
    MojoIndex,
    MojoUse,
)
from .lexer import TOKEN_NAME, Token, logical_lines
from .signature import is_close, is_op, is_open, is_word, token_text
from .workspace import (
    T_EXTERNAL,
    T_MISSING,
    T_MODULE,
    T_POSSIBLE,
    T_SYMBOLS,
    MojoWorkspace,
    Target,
)

comptime _KIND_CONSTANT: Int32 = 8
comptime _KIND_FUNCTION: Int32 = 17
comptime _KIND_SELF_PARAMETER: Int32 = 44
comptime _KIND_STRUCT: Int32 = 49
comptime _KIND_TRAIT: Int32 = 53


@fieldwise_init
struct _Scoped(Copyable, Movable):
    """A definition visible in a range: a local in its block, a struct or
    trait in its declaration."""

    var symbol: String
    var line: Int
    var col: Int
    var scope: List[Int32]


def _range(t: Token) -> List[Int32]:
    """A name token's range: a name never spans lines."""
    return [Int32(t.line), Int32(t.col), Int32(t.end_col)]


def _pos(line: Int, col: Int) -> Int:
    """A position as one number that orders positions."""
    return (line << 32) + col


def _before_end(r: List[Int32], p: Int) -> Bool:
    """Whether the position `p` is before the end of the range `r` (three or
    four elements)."""
    var end = _pos(Int(r[2]), Int(r[3])) if len(r) == 4 else _pos(Int(r[0]), Int(r[2]))
    return p < end


def _latest(candidates: List[_Scoped], line: Int, col: Int) -> Int:
    """The index of the candidate declared last before the position whose
    range holds it, or -1. Candidates are in file order, and each is declared
    inside its range, so a position after the declaration is in the range
    when it is before the range's end."""
    var best = -1
    var p = _pos(line, col)
    for k in range(len(candidates)):
        ref c = candidates[k]
        if _pos(c.line, c.col) < p and _before_end(c.scope, p):
            best = k
    return best


def _name_of(text: String, t: Token) -> String:
    """A name token's name: a backtick name without its backticks; empty for
    an unclosed one."""
    var s = token_text(text, t)
    if s.startswith("`"):
        if s.byte_length() < 2 or not s.endswith("`"):
            return String()
        return String(s[byte = 1 : s.byte_length() - 1])
    return s^


# The words that never name a symbol, and the argument conventions, which are
# keywords only when a name or `[` follows them (`out self`, `ref [o] x`): a
# local may be called `out`.
comptime _KEYWORDS: String = (
    " False None True abi alias and as assert async await break capturing"
    + " comptime continue def del elif else escaping except finally fn"
    + " for from global if import in is lambda nonlocal not or pass raise"
    + " raises return struct thin trait try var while with yield"
    + " "
)
comptime _CONVENTIONS: String = " borrowed deinit imm inout mut out owned read ref "


def _reserved(text: String, tokens: List[Token], i: Int, name: String) -> Bool:
    var word = " " + name + " "
    if word in _KEYWORDS:
        return True
    if word not in _CONVENTIONS or i + 1 >= len(tokens):
        return False
    return tokens[i + 1].kind == TOKEN_NAME or is_op(text, tokens[i + 1], "[")


def _key(line: Int, col: Int) -> String:
    return String(line) + ":" + String(col)


def _record(mut ix: MojoIndex, ws: MojoWorkspace, t: Token, name: String, target: Target, role: Int32):
    """Writes the use `name` at `t` as what `target` says it is."""
    var r = _range(t)
    if target.kind == T_SYMBOLS:
        for s in range(len(target.symbols)):
            ix.document.occurrences.append(ScipOccurrence(r.copy(), target.symbols[s], role))
        ix.resolved += 1
    elif target.kind == T_MODULE:
        ix.document.occurrences.append(ScipOccurrence(r^, ws._modules[target.module].symbol, role))
        ix.resolved += 1
    elif target.kind == T_POSSIBLE:
        ix.possible.append(MojoUse(r^, name, String()))
    elif target.kind == T_EXTERNAL:
        ix.unresolved.append(MojoUse(r^, name, SCIP_MOJO_UNRESOLVED_EXTERNAL))
    elif target.kind == T_MISSING:
        ix.unresolved.append(MojoUse(r^, name, SCIP_MOJO_UNRESOLVED_MISSING))
    else:
        ix.unresolved.append(MojoUse(r^, name, SCIP_MOJO_UNRESOLVED_UNBOUND))


struct _Scopes:
    """The definitions of the file being walked: where each is visible."""

    var defined: Dict[String, Bool]
    var info_at: Dict[String, Int]
    var locals: Dict[String, List[_Scoped]]
    var types: List[_Scoped]

    def __init__(out self, doc: ScipDocument) raises:
        self.defined = Dict[String, Bool]()
        self.info_at = Dict[String, Int]()
        self.locals = Dict[String, List[_Scoped]]()
        self.types = List[_Scoped]()
        var declared = Dict[String, List[Int32]]()
        for s in range(len(doc.symbols)):
            self.info_at[doc.symbols[s].symbol] = s
        for o in range(len(doc.occurrences)):
            declared[doc.occurrences[o].symbol] = doc.occurrences[o].enclosing_range.copy()
        for o in range(len(doc.occurrences)):
            ref occ = doc.occurrences[o]
            var line = Int(occ.range[0])
            var col = Int(occ.range[1])
            self.defined[_key(line, col)] = True
            ref info = doc.symbols[self.info_at[occ.symbol]]
            var scope = occ.enclosing_range.copy()
            var nested = info.kind == _KIND_FUNCTION or info.kind == _KIND_STRUCT or info.kind == _KIND_TRAIT or info.kind == _KIND_CONSTANT
            if occ.symbol.startswith("local ") and nested:
                # A function, type or `comptime` declared in a body is
                # visible in its owner, not only in its own declaration.
                scope = declared[info.enclosing_symbol].copy()
            if info.kind == _KIND_STRUCT or info.kind == _KIND_TRAIT:
                self.types.append(_Scoped(occ.symbol, line, col, occ.enclosing_range.copy()))
            if occ.symbol.startswith("local "):
                if info.display_name not in self.locals:
                    self.locals[info.display_name] = List[_Scoped]()
                self.locals[info.display_name].append(_Scoped(occ.symbol, line, col, scope^))


def _bare(ws: MojoWorkspace, m: Int, scopes: _Scopes, doc: ScipDocument, name: String, t: Token) raises -> Target:
    """The bare name `name` at token `t` (see the module header)."""
    if name == "Self":
        var at = _latest(scopes.types, t.line, t.col)
        if at < 0:
            return ws.lookup(m, name, 0, False)
        return ws.symbols_target(m, [scopes.types[at].symbol], 0)
    if name in scopes.locals:
        ref candidates = scopes.locals[name]
        var at = _latest(candidates, t.line, t.col)
        if at >= 0:
            var symbol = candidates[at].symbol
            var target = ws.symbols_target(m, [symbol], 0)
            ref info = doc.symbols[scopes.info_at[symbol]]
            if info.kind == _KIND_SELF_PARAMETER:
                # `self` is a value of the struct or trait of its method.
                ref method = doc.symbols[scopes.info_at[info.enclosing_symbol]]
                var owner = scopes.info_at.get(method.enclosing_symbol, -1)
                if owner >= 0 and (doc.symbols[owner].kind == _KIND_STRUCT or doc.symbols[owner].kind == _KIND_TRAIT):
                    target.type_module = m
                    target.type_symbol = method.enclosing_symbol
            return target^
    return ws.lookup(m, name, 0, False)


def _walk(ws: MojoWorkspace, m: Int) raises -> MojoIndex:
    ref table = ws._modules[m]
    ref text = table.text
    var scopes = _Scopes(table.doc)
    var ix = MojoIndex(table.doc.copy(), SCIP_MOJO_PRECISION_SYNTACTIC)
    var lines = logical_lines(text)
    var next_import = 0
    for l in range(len(lines)):
        ref tokens = lines[l].tokens
        var n = len(tokens)
        if is_import(text, lines[l]):
            # The bindings are in line order; each is met on its own line.
            while next_import < len(table.imports) and table.imports[next_import].line <= l:
                ref b = table.imports[next_import]
                next_import += 1
                if b.token >= 0:
                    _record(ix, ws, tokens[b.token], b.member, ws.binding_target(m, b, 0), SCIP_ROLE_IMPORT)
            continue
        # A decorator's name (`@name`, `@a.b`) names no symbol.
        var skip_to = 0
        if is_op(text, tokens[0], "@"):
            skip_to = 1
            while skip_to < n and tokens[skip_to].kind == TOKEN_NAME:
                skip_to += 1
                if skip_to + 1 < n and is_op(text, tokens[skip_to], "."):
                    skip_to += 1
                else:
                    break
        var depth = 0
        var chain = Target(T_POSSIBLE)
        var chain_at = -2
        for i in range(skip_to, n):
            ref t = tokens[i]
            if t.kind != TOKEN_NAME:
                if is_open(text, t):
                    depth += 1
                elif is_close(text, t):
                    depth -= 1
                continue
            var name = _name_of(text, t)
            if name.byte_length() == 0:
                continue
            if i > 0 and is_op(text, tokens[i - 1], "."):
                var receiver = chain.copy() if chain_at == i - 2 else Target(T_POSSIBLE)
                var r = ws.attribute(receiver, name, 0)
                _record(ix, ws, t, name, r, 0)
                chain = r^
                chain_at = i
                continue
            if _key(t.line, t.col) in scopes.defined or name == "_" or _reserved(text, tokens, i, name):
                continue
            if depth > 0 and i + 1 < n and is_op(text, tokens[i + 1], "="):
                continue
            var r = _bare(ws, m, scopes, table.doc, name, t)
            _record(ix, ws, t, name, r, 0)
            chain = r^
            chain_at = i
    return ix^


def index_references(mut ws: MojoWorkspace, library: String, path: String) raises -> MojoIndex:
    """The file at `path` of `library` (as added to `ws`) indexed with its
    references: its definitions, then a reference occurrence for each
    symbol each use of a name resolves to through the library's deps
    closure, in file order; the uses it cannot write as references are its
    `possible` and `unresolved` lists (see the module header).

    Raises:
        An Error beginning `scip_mojo:` when `ws` holds no such file, or a
        library lists a dep `ws` does not hold, or a closure holds two
        libraries of one import name.
    """
    ws.seal()
    return _walk(ws, ws.module_of(library, path))
