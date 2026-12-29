# =============================================================================
# definitions -- the definitions a Zig source file makes, read from its syntax.
# =============================================================================
#
# A Zig file is a struct: its members are declarations (fn, const, var,
# usingnamespace), test blocks, comptime blocks and fields. The parser walks
# the members of the file and of every container literal it meets (struct,
# enum, union, opaque, and the error set `error{...}`), wherever it stands: the
# value of a declaration, the type of a field, a parameter or return type, or a
# block (the generic type `fn List(T) type { return struct {...}; }`). Each
# member is one definition, nested under the definition whose text holds it.
# A local `const` in a block is a definition only when its value is a
# container literal; any other local is not one (a local `var` never is, its
# container's members nest under the enclosing definition). A comptime block,
# in a container or in a block, makes no definition, and the parser does not
# look inside it.
#
# The kind of a `const` comes from its value: a container literal (after
# `extern` or `packed`) makes it a struct, enum, union, opaque or error set,
# and anything else a constant. A field of an enum is a member; a field of a
# union may be a bare name; an unnamed field of a struct is a tuple field,
# named by its position from 0; `_`, the marker of a non-exhaustive enum, is
# no member. Expressions are not read further than to find
# their end and the containers inside them, so the parser never needs a type.
#
# A definition is public when another file can reach it through its
# container: a `pub` declaration, and every field, enum member and error
# name (Zig has no private field). A declaration without `pub`, and every test
# block, is private.
#
# Every definition has a SCIP symbol, `scip-zig <manager> <package> .` and the
# descriptors of its path: a namespace per segment of the file's relative path
# (the file name too), then one per enclosing definition and its own. A
# function is a method descriptor `name().`; a container a type `Name#`; any
# other declaration, field, member or error name a term `name.`; a test block
# the meta `` `test "name"`: `` (`test name` for a doctest, `test #n` for the
# n-th unnamed one in its container, from 0) and a usingnamespace the meta
# `` `usingnamespace #n`: ``. No two kinds of name share a spelling. Two
# container literals with no name of their own under one definition (two
# parameters `a: struct { x: u8 }` and `b: struct { x: u8 }`) give their
# members the same path, so such members share a symbol.
#
# Text the grammar does not take where a member must stand is refused with an
# Error that begins SCIP_ZIG_SYNTAX and names the line and column.

from kg_scip import (
    SCIP_SUFFIX_META,
    SCIP_SUFFIX_METHOD,
    SCIP_SUFFIX_NAMESPACE,
    SCIP_SUFFIX_TERM,
    SCIP_SUFFIX_TYPE,
    ScipDescriptor,
    ScipSymbol,
    format_symbol_id,
)

from .lexer import (
    _TK_DOC_COMMENT,
    _TK_CONTAINER_DOC_COMMENT,
    _TK_IDENT,
    _TK_KEYWORD,
    _TK_PUNCT,
    _TK_QUOTED_IDENT,
    _TK_STRING,
    _ZigToken,
    _byte_text,
    _bytes_equal,
    _lex_zig,
    _line_of,
    _line_starts,
    _match_brackets,
    _syntax_error,
)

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


struct _Scope(Copyable, Movable):
    """Where a definition stands: the descriptors of its path and the symbol
    id of the definition it is nested in (empty at the top of the file)."""

    var descriptors: List[ScipDescriptor]
    var symbol: String

    def __init__(out self, var descriptors: List[ScipDescriptor], var symbol: String):
        self.descriptors = descriptors^
        self.symbol = symbol^


struct _Counters(Copyable, Movable):
    """The positions a container hands out: tuple fields, unnamed tests and
    usingnamespaces, each from 0."""

    var tuple_fields: Int
    var tests: Int
    var usings: Int

    def __init__(out self):
        self.tuple_fields = 0
        self.tests = 0
        self.usings = 0


@fieldwise_init
struct _DefSyntax(Copyable, Movable, ImplicitlyCopyable):
    """Where the parts of one definition stand among the file's tokens, for
    the reference resolver: its name token, the token range of its type (a
    const's, var's or field's type, a function's return type and what
    precedes it after the parameters) and of its value (a const's or var's),
    each -1 to -1 when it has none."""

    var name_tok: Int
    var type_start: Int
    var type_end: Int
    var value_start: Int
    var value_end: Int


def _path_descriptors(relative_path: String) raises -> List[ScipDescriptor]:
    """A namespace descriptor per segment of `relative_path`."""
    if relative_path.byte_length() == 0:
        raise Error(SCIP_ZIG_PATH + ": the relative path is empty")
    var out = List[ScipDescriptor]()
    var parts = relative_path.split("/")
    for i in range(len(parts)):
        var part = String(parts[i])
        if part.byte_length() == 0 or part == "." or part == "..":
            raise Error(
                SCIP_ZIG_PATH
                + ": `"
                + relative_path
                + "` is not a relative path of a file (segment "
                + String(i + 1)
                + " is `"
                + part
                + "`)"
            )
        out.append(ScipDescriptor(part^, SCIP_SUFFIX_NAMESPACE))
    return out^


struct _Parser(Copyable, Movable):
    """The definitions parser, and after it ran what the reference resolver
    reads: the tokens, each definition's syntax, the scope symbol of each
    container literal's `{` and each function's body `{`."""

    var src: String
    var toks: List[_ZigToken]
    var partner: List[Int]
    var starts: List[Int]
    var manager: String
    var package_name: String
    var defs: List[ZigDefinition]
    var syntax: List[_DefSyntax]
    var containers: Dict[Int, String]
    var fn_ends: Dict[Int, Int]
    var bodies: Dict[Int, Int]

    def __init__(out self, source: String, var manager: String, var package_name: String) raises:
        var toks = _lex_zig(source)
        var partner = _match_brackets(source, toks)
        self.src = source
        self.toks = toks^
        self.partner = partner^
        self.starts = _line_starts(source.as_bytes())
        self.manager = manager^
        self.package_name = package_name^
        self.defs = List[ZigDefinition]()
        self.syntax = List[_DefSyntax]()
        self.containers = Dict[Int, String]()
        self.fn_ends = Dict[Int, Int]()
        self.bodies = Dict[Int, Int]()

    # ---- token tests -------------------------------------------------------

    def _kind(self, i: Int) -> Int:
        if i < 0 or i >= len(self.toks):
            return 0
        return self.toks[i].kind

    def _is(self, i: Int, kind: Int, word: String) -> Bool:
        if self._kind(i) != kind:
            return False
        var t = self.toks[i]
        return _bytes_equal(self.src.as_bytes(), t.start, t.end, word)

    def _kw(self, i: Int, word: String) -> Bool:
        return self._is(i, _TK_KEYWORD, word)

    def _punct(self, i: Int, word: String) -> Bool:
        return self._is(i, _TK_PUNCT, word)

    def _is_name(self, i: Int) -> Bool:
        var k = self._kind(i)
        return k == _TK_IDENT or k == _TK_QUOTED_IDENT

    def _text(self, i: Int) -> String:
        var t = self.toks[i]
        return _byte_text(self.src.as_bytes(), t.start, t.end)

    def _name(self, i: Int) -> String:
        """The name token `i` spells: a quoted name without `@"` and `"`."""
        var t = self.toks[i]
        if t.kind == _TK_QUOTED_IDENT:
            return _byte_text(self.src.as_bytes(), t.start + 2, t.end - 1)
        return _byte_text(self.src.as_bytes(), t.start, t.end)

    def _error(self, i: Int, var what: String) -> Error:
        var offset = len(self.src.as_bytes())
        if i < len(self.toks):
            offset = self.toks[i].start
        return _syntax_error(self.starts, offset, what^)

    def _skip(self, i: Int) -> Int:
        """The token after `i`, or after the bracket `i` opens."""
        var p = self.partner[i]
        if p > i:
            return p + 1
        return i + 1

    def _container_brace(self, i: Int) -> Int:
        """The `{` of the container literal whose keyword is token `i`
        (`struct`, `enum`, `union`, `opaque`, `error`), or -1 when token `i`
        does not start one."""
        if self._kw(i, "struct") or self._kw(i, "enum") or self._kw(i, "union") or self._kw(i, "opaque"):
            var b = i + 1
            if self._punct(b, "("):
                b = self.partner[b] + 1
            if self._punct(b, "{"):
                return b
            return -1
        if self._kw(i, "error") and self._punct(i + 1, "{"):
            return i + 1
        return -1

    def _container_kind(self, i: Int) -> Int:
        if self._kw(i, "struct"):
            return ZIG_STRUCT
        if self._kw(i, "enum"):
            return ZIG_ENUM
        if self._kw(i, "union"):
            return ZIG_UNION
        if self._kw(i, "opaque"):
            return ZIG_OPAQUE
        return ZIG_ERROR_SET

    # ---- output ------------------------------------------------------------

    def _range(self, start: Int, end: Int) -> List[Int32]:
        """The SCIP range of bytes `[start, end)`: three numbers on one line,
        four across lines."""
        var sl = _line_of(self.starts, start)
        var el = _line_of(self.starts, end)
        var sc = Int32(start - self.starts[sl])
        var ec = Int32(end - self.starts[el])
        if sl == el:
            return [Int32(sl), sc, ec]
        return [Int32(sl), sc, Int32(el), ec]

    def _join(self, a: Int, b: Int) -> String:
        """Tokens `[a, b)` as written, any space or comment between two of
        them made one space."""
        var out = String()
        var bytes = self.src.as_bytes()
        for i in range(a, b):
            var t = self.toks[i]
            if i > a and t.start > self.toks[i - 1].end:
                out += " "
            out += _byte_text(bytes, t.start, t.end)
        return out^

    def _doc(self, a: Int, b: Int) -> String:
        """The text of the doc comments `[a, b)`."""
        var out = String()
        var bytes = self.src.as_bytes()
        for i in range(a, b):
            var t = self.toks[i]
            var s = t.start + 3
            if s < t.end and bytes[s] == 0x20:
                s += 1
            var e = t.end
            if e > s and bytes[e - 1] == 0x0D:
                e -= 1
            if i > a:
                out += "\n"
            out += _byte_text(bytes, s, e)
        return out^

    def _define(
        mut self,
        parent: _Scope,
        var name: String,
        kind: Int,
        is_pub: Bool,
        var descriptor: ScipDescriptor,
        name_tok: Int,
        first: Int,
        last: Int,
        var signature: String,
        var documentation: String,
        type_start: Int = -1,
        type_end: Int = -1,
        value_start: Int = -1,
        value_end: Int = -1,
    ) raises -> _Scope:
        """Record a definition and return the scope of what nests in it."""
        var path = parent.descriptors.copy()
        path.append(descriptor^)
        var d = ZigDefinition()
        d.symbol = format_symbol_id(ScipSymbol(SCIP_ZIG_SCHEME, self.manager, self.package_name, path.copy()))
        d.name = name^
        d.kind = kind
        d.is_pub = is_pub
        d.enclosing_symbol = parent.symbol
        var nt = self.toks[name_tok]
        d.range = self._range(nt.start, nt.end)
        d.enclosing_range = self._range(self.toks[first].start, self.toks[last].end)
        d.signature = signature^
        d.documentation = documentation^
        var scope = _Scope(path^, d.symbol)
        self.defs.append(d^)
        self.syntax.append(_DefSyntax(name_tok, type_start, type_end, value_start, value_end))
        return scope^

    # ---- members -----------------------------------------------------------

    def members(mut self, open: Int, close: Int, ckind: Int, parent: _Scope) raises:
        """The members of the container whose braces are tokens `open` and
        `close` (`open` is -1 and `close` the token count for the file)."""
        if open >= 0:
            self.containers[open] = parent.symbol
        if ckind == ZIG_ERROR_SET:
            self._error_names(open, close, parent)
            return
        var counters = _Counters()
        var i = open + 1
        while i < close:
            var k = self._kind(i)
            if k == _TK_CONTAINER_DOC_COMMENT:
                i += 1
                continue
            var doc_start = i
            while self._kind(i) == _TK_DOC_COMMENT:
                i += 1
            var doc = self._doc(doc_start, i)
            if i >= close:
                break
            if self._kw(i, "test"):
                i = self._test(i, parent, counters, doc^)
            elif self._kw(i, "comptime") and self._punct(i + 1, "{"):
                i = self.partner[i + 1] + 1
            else:
                i = self._member(i, close, ckind, parent, counters, doc^)

    def _member(mut self, first: Int, close: Int, ckind: Int, parent: _Scope, mut counters: _Counters, var doc: String) raises -> Int:
        var is_pub = self._kw(first, "pub")
        var j = first + 1 if is_pub else first
        var head = j
        if self._kw(j, "export") or self._kw(j, "inline") or self._kw(j, "noinline"):
            j += 1
        elif self._kw(j, "extern"):
            j += 1
            if self._kind(j) == _TK_STRING:
                j += 1
        if self._kw(j, "threadlocal"):
            j += 1
        if self._kw(j, "fn"):
            return self._fn(first, j, close, is_pub, parent, doc^)
        if self._kw(j, "const") or self._kw(j, "var"):
            return self._var(first, j, close, is_pub, False, parent, doc^)
        if self._kw(j, "usingnamespace"):
            return self._using(first, j, close, is_pub, parent, counters, doc^)
        if is_pub or j != head:
            raise self._error(j, "expected `fn`, `const`, `var` or `usingnamespace`")
        return self._field(first, close, ckind, parent, counters, doc^)

    def _end_at(self, i: Int, limit: Int, word: String) raises -> Int:
        """The first `word` punctuation at bracket depth 0 from token `i`,
        before `limit`."""
        var k = i
        while k < limit:
            if self._punct(k, word):
                return k
            k = self._skip(k)
        raise self._error(k, "expected `" + word + "`")

    def _fn(mut self, first: Int, fn_tok: Int, limit: Int, is_pub: Bool, parent: _Scope, var doc: String) raises -> Int:
        var name_tok = fn_tok + 1
        if not self._is_name(name_tok):
            raise self._error(name_tok, "a function declaration has a name")
        if not self._punct(name_tok + 1, "("):
            raise self._error(name_tok + 1, "expected `(` after the function's name")
        # The prototype runs to the body's `{` or the `;` of a declaration
        # without one; a container in the return type is part of it.
        var k = self.partner[name_tok + 1] + 1
        while True:
            if k >= limit:
                raise self._error(k, "expected the body or `;` of function `" + self._name(name_tok) + "`")
            if self._punct(k, ";") or self._punct(k, "{"):
                break
            var brace = self._container_brace(k)
            if brace >= 0:
                k = self.partner[brace] + 1
            else:
                k = self._skip(k)
        var last = k
        if self._punct(k, "{"):
            last = self.partner[k]
            self.bodies[k] = name_tok + 1
        self.fn_ends[name_tok + 1] = last
        var scope = self._define(
            parent,
            self._name(name_tok),
            ZIG_FN,
            is_pub,
            ScipDescriptor(self._name(name_tok), SCIP_SUFFIX_METHOD),
            name_tok,
            first,
            last,
            self._join(first, k),
            doc^,
            self.partner[name_tok + 1] + 1,
            k,
        )
        self.scan(name_tok + 1, k, scope)
        if last > k:
            self.scan(k + 1, last, scope)
        return last + 1

    def _var(
        mut self, first: Int, kw: Int, limit: Int, is_pub: Bool, local: Bool, parent: _Scope, var doc: String
    ) raises -> Int:
        """A `const` or `var` declaration whose keyword is token `kw`; in a
        block (`local`), a definition only when its value is a container."""
        var name_tok = kw + 1
        if not self._is_name(name_tok):
            raise self._error(name_tok, "a `" + self._text(kw) + "` declaration has a name")
        var is_const = self._kw(kw, "const")
        # The type and value run to the `=` and the `;` at depth 0; a
        # container's braces are brackets like any other.
        var k = name_tok + 1
        while k < limit and not self._punct(k, "=") and not self._punct(k, ";"):
            k = self._skip(k)
        if k >= limit:
            raise self._error(k, "expected `=` or `;` after `" + self._name(name_tok) + "`")
        var eq = k
        var semi = k
        var kind = ZIG_CONST if is_const else ZIG_VAR
        var value = -1
        if self._punct(eq, "="):
            semi = self._end_at(eq + 1, limit, ";")
            value = eq + 1
            while self._kw(value, "extern") or self._kw(value, "packed"):
                value += 1
            if is_const and value < semi and self._container_brace(value) >= 0:
                kind = self._container_kind(value)
            else:
                value = -1
        var is_type = kind != ZIG_CONST and kind != ZIG_VAR
        if local and not is_type:
            self.scan(name_tok + 1, semi, parent)
            return semi + 1
        var head_end = eq
        if value >= 0:
            head_end = self._container_brace(value)
        var type_start = -1
        var type_end = -1
        if self._punct(name_tok + 1, ":"):
            type_start = name_tok + 2
            type_end = eq
        var value_start = -1
        var value_end = -1
        if self._punct(eq, "="):
            value_start = eq + 1
            value_end = semi
        var scope = self._define(
            parent,
            self._name(name_tok),
            kind,
            is_pub,
            ScipDescriptor(self._name(name_tok), SCIP_SUFFIX_TYPE if is_type else SCIP_SUFFIX_TERM),
            name_tok,
            first,
            semi,
            self._join(first, head_end),
            doc^,
            type_start,
            type_end,
            value_start,
            value_end,
        )
        if value >= 0:
            var brace = self._container_brace(value)
            self.scan(name_tok + 1, value, scope)
            self.members(brace, self.partner[brace], kind, scope)
            self.scan(self.partner[brace] + 1, semi, scope)
        else:
            self.scan(name_tok + 1, semi, scope)
        return semi + 1

    def _using(
        mut self, first: Int, kw: Int, limit: Int, is_pub: Bool, parent: _Scope, mut counters: _Counters, var doc: String
    ) raises -> Int:
        var semi = self._end_at(kw + 1, limit, ";")
        var n = counters.usings
        counters.usings += 1
        var scope = self._define(
            parent,
            String(),
            ZIG_USINGNAMESPACE,
            is_pub,
            ScipDescriptor("usingnamespace #" + String(n), SCIP_SUFFIX_META),
            kw,
            first,
            semi,
            self._join(first, semi),
            doc^,
        )
        self.scan(kw + 1, semi, scope)
        return semi + 1

    def _test(mut self, kw: Int, parent: _Scope, mut counters: _Counters, var doc: String) raises -> Int:
        var k = kw + 1
        var name = String()
        var meta: String
        var name_tok = kw
        if self._kind(k) == _TK_STRING:
            var t = self.toks[k]
            name = _byte_text(self.src.as_bytes(), t.start + 1, t.end - 1)
            meta = "test " + self._text(k)
            name_tok = k
            k += 1
        elif self._is_name(k):
            name = self._name(k)
            meta = "test " + self._text(k)
            name_tok = k
            k += 1
        else:
            meta = "test #" + String(counters.tests)
            counters.tests += 1
        if not self._punct(k, "{"):
            raise self._error(k, "expected the block of a test")
        var last = self.partner[k]
        var scope = self._define(
            parent,
            name^,
            ZIG_TEST,
            False,
            ScipDescriptor(meta^, SCIP_SUFFIX_META),
            name_tok,
            kw,
            last,
            self._join(kw, k),
            doc^,
        )
        self.scan(k + 1, last, scope)
        return last + 1

    def _field(
        mut self, first: Int, close: Int, ckind: Int, parent: _Scope, mut counters: _Counters, var doc: String
    ) raises -> Int:
        var i = first
        if self._kw(i, "comptime"):
            i += 1
        var end = i
        while end < close and not self._punct(end, ","):
            end = self._skip(end)
        if end == i or self._punct(i, ";"):
            raise self._error(i, "expected a declaration or a field")
        var eq = i
        while eq < end and not self._punct(eq, "="):
            eq = self._skip(eq)
        var next = end + 1 if end < close else end
        var name: String
        var name_tok = i
        var kind = ZIG_FIELD
        var type_start = eq
        if ckind == ZIG_OPAQUE:
            raise self._error(i, "an opaque type has no fields")
        if ckind == ZIG_ENUM:
            if not self._is_name(i) or (i + 1 != eq):
                raise self._error(i, "expected the name of an enum member")
            name = self._name(i)
            kind = ZIG_ENUM_MEMBER
            if name == "_":
                # The marker of a non-exhaustive enum names no member.
                return next
        elif self._is_name(i) and self._punct(i + 1, ":"):
            name = self._name(i)
            type_start = i + 2
        elif ckind == ZIG_UNION:
            if not self._is_name(i) or (i + 1 != eq):
                raise self._error(i, "expected the name of a union field")
            name = self._name(i)
        else:
            name = String(counters.tuple_fields)
            counters.tuple_fields += 1
            type_start = i
        var scope = self._define(
            parent,
            name.copy(),
            kind,
            True,
            ScipDescriptor(name^, SCIP_SUFFIX_TERM),
            name_tok,
            first,
            end - 1,
            self._join(first, eq),
            doc^,
            type_start,
            eq,
        )
        self.scan(type_start, end, scope)
        return next

    def _error_names(mut self, open: Int, close: Int, parent: _Scope) raises:
        var i = open + 1
        while i < close:
            var doc_start = i
            while self._kind(i) == _TK_DOC_COMMENT:
                i += 1
            var doc = self._doc(doc_start, i)
            if i >= close:
                break
            if not self._is_name(i):
                raise self._error(i, "expected an error name")
            if i + 1 < close and not self._punct(i + 1, ","):
                raise self._error(i + 1, "expected `,` or `}` after an error name")
            _ = self._define(
                parent,
                self._name(i),
                ZIG_ERROR_NAME,
                True,
                ScipDescriptor(self._name(i), SCIP_SUFFIX_TERM),
                i,
                i,
                i,
                self._text(i),
                doc^,
            )
            i += 2

    # ---- expressions and blocks --------------------------------------------

    def _statement_start(self, i: Int, a: Int) -> Bool:
        """Whether token `i` can begin a statement of a block whose text
        starts at token `a`: the first token, or after `{`, `}`, `;` or
        `comptime`."""
        if i == a:
            return True
        return (
            self._punct(i - 1, "{") or self._punct(i - 1, "}") or self._punct(i - 1, ";") or self._kw(i - 1, "comptime")
        )

    def scan(mut self, a: Int, b: Int, parent: _Scope) raises:
        """The definitions in the expression or block text `[a, b)`: the
        members of each container literal, nested under `parent`, and each
        local declaration whose value is a container."""
        var k = a
        while k < b:
            if self._kw(k, "comptime") and self._punct(k + 1, "{"):
                k = self.partner[k + 1] + 1
                continue
            if (self._kw(k, "const") or self._kw(k, "var")) and self._is_name(k + 1) and self._statement_start(k, a):
                k = self._var(k, k, b, False, True, parent, String())
                continue
            var brace = self._container_brace(k)
            if brace >= 0:
                self.members(brace, self.partner[brace], self._container_kind(k), parent)
                k = self.partner[brace] + 1
                continue
            k += 1


def zig_definitions(
    relative_path: String, source: String, manager: String = String(), package_name: String = String()
) raises -> List[ZigDefinition]:
    """The definitions of the Zig file at `relative_path` whose text is
    `source`, in the order their names appear.

    Raises:
        An Error beginning SCIP_ZIG_PATH when `relative_path` is empty or has
        an empty, `.` or `..` segment (it is never absolute); one beginning
        SCIP_ZIG_SYNTAX, naming the line and column, when the text is not Zig
        a parser can read the declarations of; one beginning kg_scip's
        SCIP_SYMBOL_ID when a symbol cannot be written: `manager` or
        `package_name` is `.` or begins or ends with a space, or a quoted
        name is empty (`@""`).
    """
    return _parse_zig(relative_path, source, manager, package_name).defs.copy()


def _parse_zig(relative_path: String, source: String, manager: String, package_name: String) raises -> _Parser:
    """The parser after it read the definitions of the file; what
    zig_definitions raises."""
    var root = _Scope(_path_descriptors(relative_path), String())
    var p = _Parser(source, manager, package_name)
    p.members(-1, len(p.toks), ZIG_STRUCT, root)
    return p^
