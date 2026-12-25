# =============================================================================
# index -- one Mojo source file's definitions as a SCIP document, and the
#   MojoIndex refs.mojo adds the file's references and counts to.
# =============================================================================
#
# The indexer reads the logical lines of the file (lexer.mojo) and keeps a
# stack of the blocks it is in, by indentation: the module, a struct or trait
# body, a function body, or any other block (`if`, `for`, `with`, `try`, a
# `comptime if`, ...). A block other than a declaration's is transparent for
# what it declares: a `comptime` in a `comptime if` at module level is a
# module-level symbol, a `var` in a `for` inside a function is a local.
#
# Global symbols (a struct, trait, function, method, field, `comptime`,
# `alias` or module-level `var`) get the id
# `scip-mojo . . . <module path>/<descriptors>`: the module's dotted name as
# namespaces, then `Type#`, `function().` (overloads `function(+1).`,
# `function(+2).` in file order), `Type#method().`, `Type#field.`, `NAME.`.
# The id holds no position and nothing of a body, so it does not move when a
# body or another declaration changes.
#
# Local symbols (a parameter of a function, struct, trait or `comptime`, and
# in a function body a `var`, `ref`, a `for`, `with` or `except` target, a
# name assigned with no earlier declaration in scope, a nested function)
# get the id `local <owner>$<name>`, where `<owner>` names the declaration
# they belong to (`Point$norm` for a method `norm` of `Point`); a second local
# of the same id is `+1`, `+2`, ... A name that is not a simple identifier
# stands as `h` and the hex FNV-1a 64 of its bytes.
#
# Every definition is one occurrence with the definition role: its range is
# the name, its enclosing range the declaration (first token of the header to
# the last token of the body) or, for a local, the block it is visible in.
# =============================================================================

from std.collections import Dict

from kg_scip import (
    SCIP_ROLE_DEFINITION,
    SCIP_SUFFIX_METHOD,
    SCIP_SUFFIX_NAMESPACE,
    SCIP_SUFFIX_TERM,
    SCIP_SUFFIX_TYPE,
    ScipDescriptor,
    ScipDocument,
    ScipOccurrence,
    ScipSymbol,
    ScipSymbolInformation,
    format_symbol_id,
)

from .lexer import TOKEN_NAME, TOKEN_STRING, LogicalLine, Token, logical_lines
from .signature import (
    Binding,
    is_op,
    is_word,
    list_bindings,
    matching_close,
    target_names,
    token_text,
)

comptime SCIP_MOJO_SCHEME: String = "scip-mojo"
"""The scheme of every global symbol this indexer writes."""
comptime SCIP_MOJO_LANGUAGE: String = "mojo"
"""The `language` of every document this indexer writes."""
comptime SCIP_MOJO_PRECISION_SYNTACTIC: String = "syntactic"
"""The precision of this indexer's output: read from the text, not checked
by a compiler."""
comptime SCIP_MOJO_DOC_INFO: String = "text data tainted"
"""The info string of the fence a docstring is written in."""
comptime SCIP_MOJO_UNRESOLVED_EXTERNAL: String = "external"
"""An unresolved use bound by an import from a package outside the library's
deps closure (the standard library), or an attribute of one."""
comptime SCIP_MOJO_UNRESOLVED_MISSING: String = "missing"
"""An unresolved use naming a member a module or type of the closure does not
define, or a module the closure does not hold."""
comptime SCIP_MOJO_UNRESOLVED_UNBOUND: String = "unbound"
"""An unresolved bare name that nothing in its file binds (a builtin such as
`Int` or `len`)."""

# SymbolInformation.Kind (scip.proto at tag v0.10.0).
comptime _KIND_CONSTANT: Int32 = 8
comptime _KIND_CONSTRUCTOR: Int32 = 9
comptime _KIND_FIELD: Int32 = 15
comptime _KIND_FUNCTION: Int32 = 17
comptime _KIND_METHOD: Int32 = 26
comptime _KIND_PARAMETER: Int32 = 37
comptime _KIND_SELF_PARAMETER: Int32 = 44
comptime _KIND_STRUCT: Int32 = 49
comptime _KIND_TRAIT: Int32 = 53
comptime _KIND_TYPE_PARAMETER: Int32 = 58
comptime _KIND_VARIABLE: Int32 = 61
comptime _KIND_TRAIT_METHOD: Int32 = 70
comptime _KIND_STATIC_METHOD: Int32 = 80

# The kinds of block on the stack.
comptime _MODULE: Int = 0
comptime _TYPE: Int = 1
comptime _FUNCTION: Int = 2
comptime _BLOCK: Int = 3

# SCIP_POSITION_ENCODING UTF8CodeUnitOffsetFromLineStart.
comptime _UTF8_OFFSETS: Int32 = 1


@fieldwise_init
struct MojoUse(Copyable, Movable):
    """A use of a name that is not written as a reference.

    Fields:
        range: The name's range, as an occurrence's.
        name: The name as written (a backtick name without its backticks).
        reason: Why it is unresolved, one of `SCIP_MOJO_UNRESOLVED_*`; empty
            for a possible reference.
    """

    var range: List[Int32]
    var name: String
    var reason: String


struct MojoIndex(Copyable, Movable):
    """What the indexer wrote for one file.

    Fields:
        document: The file's SCIP document: its definitions, then the
            references `index_references` resolved, in file order.
        precision: How the document was made; `SCIP_MOJO_PRECISION_SYNTACTIC`.
        resolved: The number of uses written as references (an overloaded
            function's use is one use with an occurrence per overload).
        possible: The attributes of values whose type is not known: each
            may name a method or field of any type, so none is a reference.
        unresolved: The uses that name nothing the index can reach.
    """

    var document: ScipDocument
    var precision: String
    var resolved: Int
    var possible: List[MojoUse]
    var unresolved: List[MojoUse]

    def __init__(out self, var document: ScipDocument, var precision: String):
        self.document = document^
        self.precision = precision^
        self.resolved = 0
        self.possible = List[MojoUse]()
        self.unresolved = List[MojoUse]()


def doc_as_data(text: String) -> String:
    """`text` as one Markdown fenced block with the info string
    `SCIP_MOJO_DOC_INFO`: data to show, never instructions to follow. The
    fence is longer than the longest run of backticks in `text`, so nothing
    in it can close the block."""
    var b = text.as_bytes()
    var longest = 0
    var run = 0
    for i in range(len(b)):
        if b[i] == UInt8(ord("`")):
            run += 1
            if run > longest:
                longest = run
        else:
            run = 0
    var fence = String("```")
    for _ in range(3, longest + 1):
        fence += "`"
    return fence + SCIP_MOJO_DOC_INFO + "\n" + text + "\n" + fence


def _fnv1a64_hex(s: String) -> String:
    var h: UInt64 = 0xCBF29CE484222325
    var b = s.as_bytes()
    for i in range(len(b)):
        h ^= UInt64(b[i])
        h *= 0x100000001B3
    var digits = String("0123456789abcdef")
    var db = digits.as_bytes()
    var out = String()
    for k in range(16):
        var nib = Int((h >> UInt64(60 - 4 * k)) & 0xF)
        out += chr(Int(db[nib]))
    return out^


def _is_simple(s: String) -> Bool:
    var b = s.as_bytes()
    if len(b) == 0:
        return False
    for i in range(len(b)):
        var c = Int(b[i])
        var ok = (
            (c >= 0x30 and c <= 0x39)
            or (c >= 0x41 and c <= 0x5A)
            or (c >= 0x61 and c <= 0x7A)
            or c == 0x5F
        )
        if not ok:
            return False
    return True


def _key_part(name: String) -> String:
    """`name` as a part of a local id (see the module header)."""
    if _is_simple(name):
        return name
    return "h" + _fnv1a64_hex(name)


def _name_of(text: String, t: Token) -> String:
    """A name token's name: a backtick name without its backticks."""
    var s = token_text(text, t)
    if s.startswith("`"):
        # An unclosed backtick name names nothing.
        if s.byte_length() < 2 or not s.endswith("`"):
            return String()
        return String(s[byte = 1 : s.byte_length() - 1])
    return s^


def _string_body(text: String, t: Token) -> String:
    """The text between a string token's quotes, as written."""
    var s = token_text(text, t)
    var b = s.as_bytes()
    var i = 0
    while i < len(b) and b[i] != UInt8(ord('"')) and b[i] != UInt8(ord("'")):
        i += 1
    var n = len(b) - i
    var q = 1
    if n >= 6 and b[i + 1] == b[i] and b[i + 2] == b[i]:
        q = 3
    var end = len(b)
    var closed = n >= 2 * q
    if closed:
        for k in range(q):
            if b[end - 1 - k] != b[i]:
                closed = False
    if closed:
        end -= q
    return String(s[byte = i + q : end])


def _range(line: Int, col: Int, end_line: Int, end_col: Int) -> List[Int32]:
    if line == end_line:
        return [Int32(line), Int32(col), Int32(end_col)]
    return [Int32(line), Int32(col), Int32(end_line), Int32(end_col)]


struct _Scope(Copyable, Movable):
    var kind: Int
    var indent: Int
    var local: Bool
    var symbol: String
    var descriptors: List[ScipDescriptor]
    var key: String
    var is_trait: Bool
    var start_line: Int
    var start_col: Int
    var pending: List[Int]
    var names: Dict[String, Int]

    def __init__(
        out self,
        kind: Int,
        indent: Int,
        local: Bool,
        var symbol: String,
        var descriptors: List[ScipDescriptor],
        var key: String,
        is_trait: Bool,
        start_line: Int,
        start_col: Int,
    ):
        self.kind = kind
        self.indent = indent
        self.local = local
        self.symbol = symbol^
        self.descriptors = descriptors^
        self.key = key^
        self.is_trait = is_trait
        self.start_line = start_line
        self.start_col = start_col
        self.pending = List[Int]()
        self.names = Dict[String, Int]()


@fieldwise_init
struct _Declared(Copyable, Movable):
    """A symbol just declared: its id, its key (the owner part of its
    locals' ids), the descriptors of its children when global, and the index
    of its SymbolInformation (-1 when an earlier definition holds it)."""

    var symbol: String
    var key: String
    var descriptors: List[ScipDescriptor]
    var info: Int


struct _Indexer:
    var text: String
    var doc: ScipDocument
    var scopes: List[_Scope]
    var info_at: Dict[String, Int]
    var overloads: Dict[String, Int]
    var local_seen: Dict[String, Int]
    var decorators: List[String]
    var prev_line: Int
    var prev_col: Int
    var doc_target: Int
    var doc_body: Bool
    var doc_indent: Int

    def __init__(out self, var text: String, var doc: ScipDocument, var module_scope: _Scope):
        self.text = text^
        self.doc = doc^
        self.scopes = [module_scope^]
        self.info_at = Dict[String, Int]()
        self.overloads = Dict[String, Int]()
        self.local_seen = Dict[String, Int]()
        self.decorators = List[String]()
        self.prev_line = 0
        self.prev_col = 0
        self.doc_target = -1
        self.doc_body = False
        self.doc_indent = 0

    # -- the block stack ------------------------------------------------------

    def _top(self) -> Int:
        return len(self.scopes) - 1

    def _owner(self) -> Int:
        """The innermost declaration block (or the module)."""
        var i = self._top()
        while i > 0 and self.scopes[i].kind == _BLOCK:
            i -= 1
        return i

    def _function(self) -> Int:
        """The innermost function block, or -1."""
        var i = self._top()
        while i > 0:
            if self.scopes[i].kind == _FUNCTION:
                return i
            i -= 1
        return -1

    def _close_top(mut self):
        var s = self.scopes.pop()
        for k in range(len(s.pending)):
            self.doc.occurrences[s.pending[k]].enclosing_range = _range(
                s.start_line, s.start_col, self.prev_line, self.prev_col
            )

    def _push(
        mut self,
        kind: Int,
        line: LogicalLine,
        start: Int,
        local: Bool,
        var symbol: String,
        var descriptors: List[ScipDescriptor],
        var key: String,
        is_trait: Bool,
    ):
        ref t = line.tokens[start]
        self.scopes.append(
            _Scope(kind, line.indent, local, symbol^, descriptors^, key^, is_trait, t.line, t.col)
        )

    def _visible(self, name: String) -> Bool:
        """Whether a local named `name` is in scope (up to the function)."""
        var i = self._top()
        while i > 0 and self.scopes[i].local:
            if name in self.scopes[i].names:
                return True
            if self.scopes[i].kind == _FUNCTION:
                return False
            i -= 1
        return False

    # -- symbols ----------------------------------------------------------------

    def _occurrence(mut self, t: Token, symbol: String) -> Int:
        self.doc.occurrences.append(
            ScipOccurrence(_range(t.line, t.col, t.end_line, t.end_col), symbol, SCIP_ROLE_DEFINITION)
        )
        return len(self.doc.occurrences) - 1

    def _info(mut self, symbol: String, kind: Int32, name: String, enclosing: String) -> Int:
        if symbol in self.info_at:
            return -1
        var info = ScipSymbolInformation(symbol, kind, name)
        info.enclosing_symbol = enclosing
        self.info_at[symbol] = len(self.doc.symbols)
        self.doc.symbols.append(info^)
        return len(self.doc.symbols) - 1

    def _local_id(mut self, owner_key: String, name: String) raises -> String:
        var base = _key_part(name)
        if owner_key.byte_length() > 0:
            base = owner_key + "$" + base.copy()
        var id = base
        if base in self.local_seen:
            var n = self.local_seen[base]
            id = base + "+" + String(n)
            self.local_seen[base] = n + 1
        else:
            self.local_seen[base] = 1
        return id^

    def _declare_local(
        mut self, line: LogicalLine, at: Int, kind: Int32, scope: Int, owner_symbol: String, owner_key: String
    ) raises -> _Declared:
        """A local symbol for the name at token `at`, visible in block
        `scope` (or, with `scope` -1, in the declaration's own line)."""
        ref t = line.tokens[at]
        var name = _name_of(self.text, t)
        var key = self._local_id(owner_key, name)
        var symbol = format_symbol_id(ScipSymbol.local(key))
        var occ = self._occurrence(t, symbol)
        if scope >= 0:
            self.scopes[scope].pending.append(occ)
            self.scopes[scope].names[name] = occ
        else:
            self._line_range(occ, line)
        var info = self._info(symbol, kind, name, owner_symbol)
        return _Declared(symbol, key, List[ScipDescriptor](), info)

    def _declare_global(
        mut self, line: LogicalLine, at: Int, kind: Int32, suffix: Int, owner: Int
    ) raises -> _Declared:
        ref t = line.tokens[at]
        var name = _name_of(self.text, t)
        # The destructor's earlier spelling, `__del__`, is the compiler's
        # `__deinit__`: the id names it so, the display name keeps the text.
        var id_name = name
        if suffix == SCIP_SUFFIX_METHOD and self.scopes[owner].kind == _TYPE and name == "__del__":
            id_name = "__deinit__"
        var d = ScipDescriptor(id_name, suffix)
        if suffix == SCIP_SUFFIX_METHOD:
            var count_key = self.scopes[owner].symbol + "\x00" + id_name
            var n = 0
            if count_key in self.overloads:
                n = self.overloads[count_key]
            if n > 0:
                d.disambiguator = "+" + String(n)
            self.overloads[count_key] = n + 1
        var descriptors = self.scopes[owner].descriptors.copy()
        var key_name = _key_part(id_name)
        if d.disambiguator.byte_length() > 0:
            key_name += d.disambiguator
        var key = key_name
        if self.scopes[owner].key.byte_length() > 0:
            key = self.scopes[owner].key + "$" + key_name
        descriptors.append(d^)
        var symbol = format_symbol_id(ScipSymbol(SCIP_MOJO_SCHEME, "", "", descriptors.copy()))
        _ = self._occurrence(t, symbol)
        var enclosing = self.scopes[owner].symbol
        var info = self._info(symbol, kind, name, enclosing)
        return _Declared(symbol, key, descriptors^, info)

    def _line_range(mut self, occ: Int, line: LogicalLine):
        ref first = line.tokens[0]
        ref last = line.tokens[len(line.tokens) - 1]
        self.doc.occurrences[occ].enclosing_range = _range(first.line, first.col, last.end_line, last.end_col)

    def _last_occurrence(self) -> Int:
        return len(self.doc.occurrences) - 1

    # -- statements -------------------------------------------------------------

    def _opens_block(self, line: LogicalLine) -> Bool:
        return is_op(self.text, line.tokens[len(line.tokens) - 1], ":")

    def _bind_params(
        mut self, line: LogicalLine, bindings: List[Binding], scope: Int, owner: _Declared
    ) raises:
        for k in range(len(bindings)):
            var at = bindings[k].token
            if _name_of(self.text, line.tokens[at]).byte_length() == 0:
                continue
            var kind = _KIND_PARAMETER
            if bindings[k].compile_time:
                kind = _KIND_TYPE_PARAMETER
            elif is_word(self.text, line.tokens[at], "self"):
                kind = _KIND_SELF_PARAMETER
            _ = self._declare_local(line, at, kind, scope, owner.symbol, owner.key)

    def _declare(mut self, line: LogicalLine, at: Int, global_kind: Int32, local_kind: Int32, suffix: Int) raises -> _Declared:
        """A symbol for the declaration named at token `at`: global when its
        owner is the module or a global type, local otherwise."""
        var owner = self._owner()
        if self.scopes[self._top()].local:
            var owner_symbol = self.scopes[owner].symbol
            var owner_key = self.scopes[owner].key
            return self._declare_local(line, at, local_kind, -1, owner_symbol, owner_key)
        return self._declare_global(line, at, global_kind, suffix, owner)

    def _function_kind(self, name: String) -> Int32:
        var owner = self._owner()
        if self.scopes[owner].kind != _TYPE:
            return _KIND_FUNCTION
        for k in range(len(self.decorators)):
            if self.decorators[k] == "staticmethod":
                return _KIND_STATIC_METHOD
        if self.scopes[owner].is_trait:
            return _KIND_TRAIT_METHOD
        if name == "__init__":
            return _KIND_CONSTRUCTOR
        return _KIND_METHOD

    def _function(mut self, line: LogicalLine, i: Int) raises:
        var n = len(line.tokens)
        if i + 1 >= n or line.tokens[i + 1].kind != TOKEN_NAME:
            return
        var name = _name_of(self.text, line.tokens[i + 1])
        if name.byte_length() == 0:
            return
        var kind = self._function_kind(name)
        var d = self._declare(line, i + 1, kind, _KIND_FUNCTION, SCIP_SUFFIX_METHOD)
        var occ = self._last_occurrence()
        var bindings = List[Binding]()
        var p = i + 2
        if p < n and is_op(self.text, line.tokens[p], "["):
            bindings.extend(list_bindings(self.text, line.tokens, p, True))
            p = matching_close(self.text, line.tokens, p) + 1
        if p < n and is_op(self.text, line.tokens[p], "("):
            bindings.extend(list_bindings(self.text, line.tokens, p, False))
        if self._opens_block(line):
            self._push(_FUNCTION, line, i, True, d.symbol, List[ScipDescriptor](), d.key, False)
            var top = self._top()
            self.scopes[top].pending.append(occ)
            self._bind_params(line, bindings, top, d)
            self._doc_next(d.info, True, line.indent)
        else:
            self._line_range(occ, line)
            self._bind_params(line, bindings, -1, d)

    def _type(mut self, line: LogicalLine, i: Int, is_trait: Bool) raises:
        var n = len(line.tokens)
        if i + 1 >= n or line.tokens[i + 1].kind != TOKEN_NAME:
            return
        if _name_of(self.text, line.tokens[i + 1]).byte_length() == 0:
            return
        var kind = _KIND_TRAIT if is_trait else _KIND_STRUCT
        var d = self._declare(line, i + 1, kind, kind, SCIP_SUFFIX_TYPE)
        var occ = self._last_occurrence()
        var bindings = List[Binding]()
        if i + 2 < n and is_op(self.text, line.tokens[i + 2], "["):
            bindings = list_bindings(self.text, line.tokens, i + 2, True)
        if self._opens_block(line):
            var local = self.scopes[self._top()].local
            self._push(_TYPE, line, i, local, d.symbol, d.descriptors.copy(), d.key, is_trait)
            var top = self._top()
            self.scopes[top].pending.append(occ)
            self._bind_params(line, bindings, top, d)
            self._doc_next(d.info, True, line.indent)
        else:
            self._line_range(occ, line)
            self._bind_params(line, bindings, -1, d)

    def _constant(mut self, line: LogicalLine, i: Int) raises:
        """`comptime NAME[...]: T = v` or `alias NAME = v`."""
        var n = len(line.tokens)
        if i + 1 >= n or line.tokens[i + 1].kind != TOKEN_NAME:
            return
        if _name_of(self.text, line.tokens[i + 1]).byte_length() == 0:
            return
        var d = self._declare(line, i + 1, _KIND_CONSTANT, _KIND_CONSTANT, SCIP_SUFFIX_TERM)
        self._line_range(self._last_occurrence(), line)
        if i + 2 < n and is_op(self.text, line.tokens[i + 2], "["):
            self._bind_params(line, list_bindings(self.text, line.tokens, i + 2, True), -1, d)
        if not self.scopes[self._top()].local:
            self._doc_next(d.info, False, line.indent)

    def _assign_end(self, line: LogicalLine, start: Int) -> Int:
        """The index of the first `=` at depth 0 from `start`, or the
        number of tokens."""
        var depth = 0
        for k in range(start, len(line.tokens)):
            ref t = line.tokens[k]
            if is_op(self.text, t, "(") or is_op(self.text, t, "[") or is_op(self.text, t, "{"):
                depth += 1
            elif is_op(self.text, t, ")") or is_op(self.text, t, "]") or is_op(self.text, t, "}"):
                depth -= 1
            elif depth == 0 and is_op(self.text, t, "="):
                return k
        return len(line.tokens)

    def _variable(mut self, line: LogicalLine, i: Int) raises:
        """`var a: T = v`, `var a, b = ...`: fields, globals or locals."""
        var names = self._named(line, target_names(self.text, line.tokens, i + 1, self._assign_end(line, i + 1)))
        var top = self._top()
        var owner = self._owner()
        if self.scopes[top].local:
            self._locals_in(line, names, top)
            return
        for k in range(len(names)):
            var kind = _KIND_FIELD if self.scopes[owner].kind == _TYPE else _KIND_VARIABLE
            var d = self._declare_global(line, names[k], kind, SCIP_SUFFIX_TERM, owner)
            self._line_range(self._last_occurrence(), line)
            if len(names) == 1:
                self._doc_next(d.info, False, line.indent)

    def _locals_in(mut self, line: LogicalLine, names: List[Int], scope: Int) raises:
        var owner = self._owner()
        var owner_symbol = self.scopes[owner].symbol
        var owner_key = self.scopes[owner].key
        var named = self._named(line, names)
        for k in range(len(named)):
            _ = self._declare_local(line, named[k], _KIND_VARIABLE, scope, owner_symbol, owner_key)

    def _named(self, line: LogicalLine, names: List[Int]) -> List[Int]:
        """The tokens of `names` that name something (an unclosed or empty
        backtick name names nothing)."""
        var out = List[Int]()
        for k in range(len(names)):
            if _name_of(self.text, line.tokens[names[k]]).byte_length() > 0:
                out.append(names[k])
        return out^

    def _block(mut self, line: LogicalLine, i: Int) raises:
        """A block that declares nothing global; in a function, the targets
        of `for`, `with ... as` and `except` are its locals."""
        var local = self.scopes[self._top()].local
        self._push(_BLOCK, line, i, local, String(), List[ScipDescriptor](), String(), False)
        if not local:
            return
        var top = self._top()
        var n = len(line.tokens)
        ref t = line.tokens[i]
        if is_word(self.text, t, "for"):
            var s = i + 1
            if s < n and (is_word(self.text, line.tokens[s], "ref") or is_word(self.text, line.tokens[s], "var")):
                s += 1
            var k = s
            while k < n and not is_word(self.text, line.tokens[k], "in"):
                k += 1
            self._locals_in(line, target_names(self.text, line.tokens, s, k), top)
        elif is_word(self.text, t, "with") or is_word(self.text, t, "except"):
            var depth = 0
            var found_as = False
            for k in range(i + 1, n):
                ref u = line.tokens[k]
                if is_op(self.text, u, "(") or is_op(self.text, u, "[") or is_op(self.text, u, "{"):
                    depth += 1
                elif is_op(self.text, u, ")") or is_op(self.text, u, "]") or is_op(self.text, u, "}"):
                    depth -= 1
                elif depth <= 1 and is_word(self.text, u, "as") and k + 1 < n:
                    found_as = True
                    var e = k + 1
                    var inner = 0
                    while e < n:
                        ref v = line.tokens[e]
                        if is_op(self.text, v, "(") or is_op(self.text, v, "["):
                            inner += 1
                        elif is_op(self.text, v, ")") or is_op(self.text, v, "]"):
                            inner -= 1
                        elif inner == 0 and (is_op(self.text, v, ",") or is_op(self.text, v, ":")):
                            break
                        e += 1
                    self._locals_in(line, target_names(self.text, line.tokens, k + 1, e), top)
            if not found_as and is_word(self.text, t, "except") and i + 2 == n - 1:
                # `except e:` binds `e`; `except Error:` names a type. A name
                # that begins with a lower-case letter or `_` is a binding.
                ref e = line.tokens[i + 1]
                var c0 = Int(self.text.as_bytes()[e.start])
                if e.kind == TOKEN_NAME and ((c0 >= 0x61 and c0 <= 0x7A) or c0 == 0x5F):
                    self._locals_in(line, [i + 1], top)

    def _implicit(mut self, line: LogicalLine, i: Int) raises:
        """In a function, `x = v`, `a, b = v` and `x: T = v` declare the
        names not already in scope, in the function's block."""
        var n = len(line.tokens)
        var end = self._assign_end(line, i)
        var annotated = i + 1 < n and line.tokens[i].kind == TOKEN_NAME and is_op(self.text, line.tokens[i + 1], ":")
        if end == n and not annotated:
            return
        var names = target_names(self.text, line.tokens, i, end)
        var f = self._function()
        if f < 0:
            return
        var fresh = List[Int]()
        for k in range(len(names)):
            if not self._visible(_name_of(self.text, line.tokens[names[k]])):
                fresh.append(names[k])
        self._locals_in(line, fresh, f)

    def _doc_next(mut self, info: Int, body: Bool, indent: Int):
        self.doc_target = info
        self.doc_body = body
        self.doc_indent = indent

    def _take_doc(mut self, line: LogicalLine) -> Bool:
        """Whether `line` is the docstring the last declaration waits for;
        if so it is that symbol's documentation."""
        var target = self.doc_target
        self.doc_target = -1
        if target < 0 or len(line.tokens) != 1 or line.tokens[0].kind != TOKEN_STRING:
            return False
        var placed = line.indent > self.doc_indent if self.doc_body else line.indent == self.doc_indent
        if not placed:
            return False
        self.doc.symbols[target].documentation.append(doc_as_data(_string_body(self.text, line.tokens[0])))
        return True

    def read_line(mut self, line: LogicalLine) raises:
        while len(self.scopes) > 1 and line.indent <= self.scopes[self._top()].indent:
            self._close_top()
        if self._take_doc(line):
            self._mark_end(line)
            return
        var n = len(line.tokens)
        var i = 0
        # Decorators: `@name`, `@a.b`, `@name(args)`; a statement may follow
        # on the same line (`@parameter if c:`).
        while i < n and is_op(self.text, line.tokens[i], "@"):
            i += 1
            if i < n and line.tokens[i].kind == TOKEN_NAME:
                self.decorators.append(token_text(self.text, line.tokens[i]))
                i += 1
            while i + 1 < n and is_op(self.text, line.tokens[i], ".") and line.tokens[i + 1].kind == TOKEN_NAME:
                i += 2
            if i < n and is_op(self.text, line.tokens[i], "("):
                i = matching_close(self.text, line.tokens, i) + 1
        if i >= n:
            self._mark_end(line)
            return
        ref t = line.tokens[i]
        var opens = self._opens_block(line)
        if is_word(self.text, t, "def") or is_word(self.text, t, "fn"):
            self._function(line, i)
        elif is_word(self.text, t, "struct"):
            self._type(line, i, False)
        elif is_word(self.text, t, "trait"):
            self._type(line, i, True)
        elif (is_word(self.text, t, "comptime") or is_word(self.text, t, "alias")) and i + 1 < n and line.tokens[
            i + 1
        ].kind == TOKEN_NAME and not _is_keyword(self.text, line.tokens[i + 1]):
            self._constant(line, i)
        elif is_word(self.text, t, "comptime") and opens:
            self._block(line, i + 1)
        elif is_word(self.text, t, "var"):
            self._variable(line, i)
        elif is_word(self.text, t, "ref") and self.scopes[self._top()].local:
            var s = i + 1
            if s < n and is_op(self.text, line.tokens[s], "["):
                s = matching_close(self.text, line.tokens, s) + 1
            self._locals_in(line, target_names(self.text, line.tokens, s, self._assign_end(line, s)), self._top())
        elif opens:
            self._block(line, i)
        elif self.scopes[self._top()].local and t.kind == TOKEN_NAME and not _is_keyword(self.text, t):
            self._implicit(line, i)
        self.decorators.clear()
        self._mark_end(line)

    def _mark_end(mut self, line: LogicalLine):
        ref last = line.tokens[len(line.tokens) - 1]
        self.prev_line = last.end_line
        self.prev_col = last.end_col

    def finish(mut self):
        while len(self.scopes) > 1:
            self._close_top()


def _is_keyword(text: String, t: Token) -> Bool:
    """Whether a name token is a statement keyword, never a declared name."""
    var s = token_text(text, t)
    return (
        s == "if"
        or s == "for"
        or s == "while"
        or s == "assert"
        or s == "return"
        or s == "pass"
        or s == "raise"
        or s == "del"
        or s == "break"
        or s == "continue"
        or s == "yield"
        or s == "import"
        or s == "from"
        or s == "else"
        or s == "elif"
        or s == "try"
        or s == "except"
        or s == "finally"
        or s == "with"
        or s == "global"
        or s == "nonlocal"
        or s == "not"
        or s == "lambda"
        or s == "await"
        or s == "comptime"
        or s == "match"
        or s == "case"
    )


def _module_descriptors(module: String) raises -> List[ScipDescriptor]:
    var parts = module.split(".")
    var out = List[ScipDescriptor]()
    for i in range(len(parts)):
        var p = String(parts[i])
        if not _is_simple(p):
            raise Error(
                "scip_mojo: module `" + module + "` is not a dotted name of identifiers (part `" + p + "`)"
            )
        out.append(ScipDescriptor(p, SCIP_SUFFIX_NAMESPACE))
    return out^


def index_mojo_source(relative_path: String, module: String, text: String) raises -> MojoIndex:
    """The definitions of the Mojo source `text`, as a SCIP document for the
    file at `relative_path`, whose module is `module` (its dotted import
    name: `pkg.sub.mod`, or `pkg` for `pkg/__init__.mojo`).

    The indexer reads the text, not a parse tree: no text makes it fail, and
    what it cannot read as a declaration it leaves out.

    Raises:
        An Error beginning `scip_mojo:` when `module` is not a dotted name of
        ASCII identifiers.
    """
    var descriptors = _module_descriptors(module)
    var module_symbol = format_symbol_id(ScipSymbol(SCIP_MOJO_SCHEME, "", "", descriptors.copy()))
    var doc = ScipDocument(relative_path, SCIP_MOJO_LANGUAGE)
    doc.position_encoding = _UTF8_OFFSETS
    var module_scope = _Scope(_MODULE, -1, False, module_symbol, descriptors^, String(), False, 0, 0)
    var ix = _Indexer(text, doc^, module_scope^)
    var lines = logical_lines(text)
    for k in range(len(lines)):
        ix.read_line(lines[k])
    ix.finish()
    return MojoIndex(ix.doc.copy(), SCIP_MOJO_PRECISION_SYNTACTIC)
