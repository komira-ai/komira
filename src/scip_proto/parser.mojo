# =============================================================================
# parser -- one `.proto` file's package, imports, definitions and type names.
# =============================================================================
#
# A syntactic reading of proto2, proto3 and editions files, statement by
# statement, the way protoc's parser reads them. What it keeps:
#
#   package       the file's package (one `package` statement, wherever it
#                 is; a second one is refused);
#   imports       each `import`, `import public`, `import weak` and (edition
#                 2024) `import option` path, with the range of its string;
#   definitions   messages (and proto2 groups, as the message a group
#                 declares), fields (of a message, of a oneof, of an `extend`
#                 block, and map fields), enums, enum values, services and
#                 methods, each with its proto full name, its SCIP descriptor
#                 path, the range of its name, the range of the whole
#                 definition and its leading comment;
#   type names    each non-scalar type a field, a map value, a method's
#                 request or response, or an `extend` names, as written, with
#                 the scope protoc resolves it from.
#
# What it reads past: the edition 2024 `export` and `local` before a message
# or an enum, `syntax` and `edition` statements, every `option`
# statement and every `[...]` field or value option (aggregate values in
# `{...}` included), `reserved` and `extensions` statements, and empty `;`
# statements. Nothing in them is checked beyond their brackets balancing and
# their ending in `;`.
#
# Anything else is refused with SCIP_PROTO_SYNTAX naming the file, the line
# and the column of the token it did not expect, and the end of the file
# where a statement or a block is not finished.

from std.builtin.swap import swap

from kg_scip import (
    SCIP_SUFFIX_METHOD,
    SCIP_SUFFIX_NAMESPACE,
    SCIP_SUFFIX_TERM,
    SCIP_SUFFIX_TYPE,
    ScipDescriptor,
)

from .lexer import TOKEN_IDENT, TOKEN_NUMBER, TOKEN_STRING, Token, lex, syntax_error

comptime DEF_MESSAGE: Int = 1
comptime DEF_FIELD: Int = 2
comptime DEF_ENUM: Int = 3
comptime DEF_ENUM_VALUE: Int = 4
comptime DEF_SERVICE: Int = 5
comptime DEF_METHOD: Int = 6


@fieldwise_init
struct Definition(Copyable, Movable):
    """One definition of a file.

    Fields:
        kind: Which `DEF_*` it is.
        full_name: Its proto full name, the name protoc looks it up by (an
            enum value's is its enum's sibling: `pkg.Color` holds
            `pkg.RED`).
        descriptors: Its SCIP descriptor path, the package's namespaces
            first (an enum value is a term of its enum).
        name: Its own name.
        range: The range of its name.
        enclosing_range: The range of the whole definition, from its first
            token to its `;` or `}`.
        doc: Its leading comment lines.
    """

    var kind: Int
    var full_name: String
    var descriptors: List[ScipDescriptor]
    var name: String
    var range: List[Int32]
    var enclosing_range: List[Int32]
    var doc: List[String]


@fieldwise_init
struct TypeRef(Copyable, Movable):
    """A type named in a file.

    Fields:
        scope: The full name of the scope protoc resolves it from (a message
            for its fields, a service for its methods, the scope of an
            `extend` block for its extendee and fields); empty at the top of
            a file with no package.
        name: The name as written, a leading `.` kept.
        range: Its range, from its first token to its last.
        owner: The index in the file's definitions of the field whose type
            it is; -1 for a method's types and an extendee.
    """

    var scope: String
    var name: String
    var range: List[Int32]
    var owner: Int


@fieldwise_init
struct Import(Copyable, Movable):
    """An `import` statement.

    Fields:
        path: The imported path.
        public: Whether it is `import public`.
        types: Whether its types are visible to the importing file (all but
            an edition 2024 `import option`, which imports options only).
        range: The range of the path's string.
    """

    var path: String
    var public: Bool
    var types: Bool
    var range: List[Int32]


struct ParsedFile(Movable):
    """What `parse_proto` reads from a file.

    Fields:
        package: The package, empty when there is none.
        imports: The imports, in order.
        definitions: The definitions, in the order they start.
        refs: The non-scalar type names, in order.
    """

    var package: String
    var imports: List[Import]
    var definitions: List[Definition]
    var refs: List[TypeRef]

    def __init__(out self):
        self.package = String()
        self.imports = List[Import]()
        self.definitions = List[Definition]()
        self.refs = List[TypeRef]()


def token_range(a: Token, b: Token) -> List[Int32]:
    """The SCIP range from the start of `a` to the end of `b`: three
    elements on one line, four across lines."""
    if a.line == b.end_line:
        return [Int32(a.line), Int32(a.start), Int32(b.end)]
    return [Int32(a.line), Int32(a.start), Int32(b.end_line), Int32(b.end)]


def is_scalar(name: String) -> Bool:
    """Whether `name` is one of protobuf's scalar types."""
    return (
        name == "double"
        or name == "float"
        or name == "int32"
        or name == "int64"
        or name == "uint32"
        or name == "uint64"
        or name == "sint32"
        or name == "sint64"
        or name == "fixed32"
        or name == "fixed64"
        or name == "sfixed32"
        or name == "sfixed64"
        or name == "bool"
        or name == "string"
        or name == "bytes"
    )


def _join(scope: String, name: String) -> String:
    if scope.byte_length() == 0:
        return name
    return scope + "." + name


def _with(descs: List[ScipDescriptor], name: String, suffix: Int) -> List[ScipDescriptor]:
    var out = descs.copy()
    out.append(ScipDescriptor(name, suffix))
    return out^


def _is_open(t: Token) -> Bool:
    return t.is_punct("{") or t.is_punct("[") or t.is_punct("(") or t.is_punct("<")


def _is_close(t: Token) -> Bool:
    return t.is_punct("}") or t.is_punct("]") or t.is_punct(")") or t.is_punct(">")


struct _Parser(Movable):
    var path: String
    var tokens: List[Token]
    var pos: Int
    var out: ParsedFile
    var package_descs: List[ScipDescriptor]

    def __init__(out self, path: String, var tokens: List[Token]):
        self.path = path
        self.tokens = tokens^
        self.pos = 0
        self.out = ParsedFile()
        self.package_descs = List[ScipDescriptor]()

    # ---- tokens ----------------------------------------------------------

    def _at_end(self) -> Bool:
        return self.pos >= len(self.tokens)

    def _end_error(self, inside: String) -> Error:
        """The refusal of a file that ends inside `inside`, at the end of
        its last token (only called once a token was read)."""
        ref last = self.tokens[len(self.tokens) - 1]
        return syntax_error(self.path, last.end_line, last.end, "the file ends inside " + inside)

    def _unexpected(self, t: Token, what: String) -> Error:
        return syntax_error(self.path, t.line, t.start, "expected " + what + ", found `" + t.text + "`")

    def _peek(self, inside: String) raises -> Token:
        if self._at_end():
            raise self._end_error(inside)
        return self.tokens[self.pos].copy()

    def _peek_at(self, ahead: Int) -> Optional[Token]:
        var i = self.pos + ahead
        if i < len(self.tokens):
            return self.tokens[i].copy()
        return None

    def _next(mut self, inside: String) raises -> Token:
        var t = self._peek(inside)
        self.pos += 1
        return t^

    def _last(self) -> Token:
        """The token consumed last (only called after one was)."""
        return self.tokens[self.pos - 1].copy()

    def _punct(mut self, p: String, inside: String) raises -> Token:
        var t = self._next(inside)
        if not t.is_punct(p):
            raise self._unexpected(t, "`" + p + "`")
        return t^

    def _ident(mut self, inside: String) raises -> Token:
        var t = self._next(inside)
        if t.kind != TOKEN_IDENT:
            raise self._unexpected(t, "a name")
        return t^

    def _number(mut self, inside: String) raises -> Token:
        var t = self._next(inside)
        if t.kind != TOKEN_NUMBER:
            raise self._unexpected(t, "a number")
        return t^

    def _skip_visibility(mut self):
        """Reads past an edition 2024 `export` or `local` before `message` or
        `enum` and a name (a field of a type named `export` is left). Only
        called with a token ahead."""
        ref t = self.tokens[self.pos]
        if not (t.is_word("export") or t.is_word("local")):
            return
        var kw = self._peek_at(1)
        var name = self._peek_at(2)
        if not kw or not name:
            return
        if (kw.value().is_word("message") or kw.value().is_word("enum")) and name.value().kind == TOKEN_IDENT:
            self.pos += 1

    def _skip_balanced(mut self, inside: String) raises:
        """Reads tokens up to the `;` that ends a statement, or, when the
        next token opens a bracket, up to the bracket that closes it."""
        var depth = 0
        var bracketed = _is_open(self._peek(inside))
        while True:
            var t = self._next(inside)
            if _is_open(t):
                depth += 1
            elif _is_close(t):
                if depth == 0:
                    raise self._unexpected(t, "`;`")
                depth -= 1
                if bracketed and depth == 0:
                    return
            elif t.is_punct(";") and depth == 0:
                return

    # ---- definitions -----------------------------------------------------

    def _define(
        mut self,
        kind: Int,
        full_name: String,
        var descs: List[ScipDescriptor],
        name: Token,
        first: Token,
    ) -> Int:
        """Adds a definition whose whole range ends at the token consumed
        last; returns its index (`_close` moves the end on)."""
        self.out.definitions.append(
            Definition(
                kind,
                full_name,
                descs^,
                name.text,
                token_range(name, name),
                token_range(first, self._last()),
                first.doc.copy(),
            )
        )
        return len(self.out.definitions) - 1

    def _close(mut self, index: Int, first: Token):
        """Ends definition `index`'s whole range at the token consumed last."""
        self.out.definitions[index].enclosing_range = token_range(first, self._last())

    def _type_name(mut self, scope: String, owner: Int, inside: String) raises:
        """Reads a type name; records it when it is not a scalar."""
        var first = self._peek(inside)
        var name = String()
        if first.is_punct("."):
            _ = self._next(inside)
            name = "."
        name += self._ident(inside).text
        while not self._at_end() and self.tokens[self.pos].is_punct("."):
            _ = self._next(inside)
            name += "." + self._ident(inside).text
        if name.find(".").or_else(-1) < 0 and is_scalar(name):
            return
        self.out.refs.append(TypeRef(scope, name, token_range(first, self._last()), owner))

    def _field_tail(mut self, inside: String) raises:
        """`= <number> [options] ;` after a field's name."""
        _ = self._punct("=", inside)
        _ = self._number(inside)
        if self._peek(inside).is_punct("["):
            self._skip_balanced(inside)
        _ = self._punct(";", inside)

    def _field(mut self, scope: String, descs: List[ScipDescriptor]) raises:
        """A field, a map field or a group of a message, a oneof or an
        `extend` block whose scope is `scope`."""
        comptime inside = "a field"
        var first = self._peek(inside)
        if first.is_word("optional") or first.is_word("required") or first.is_word("repeated"):
            _ = self._next(inside)
        var t = self._peek(inside)
        if t.is_word("group"):
            var after = self._peek_at(1)
            if after and after.value().kind == TOKEN_IDENT:
                self._group(scope, descs, first)
                return
        if t.is_word("map"):
            var after = self._peek_at(1)
            if after and after.value().is_punct("<"):
                self._map_field(scope, descs, first)
                return
        # The definition comes before its type so the type can name it.
        var index = len(self.out.definitions)
        self._type_name(scope, index, inside)
        var name = self._ident(inside)
        _ = self._define(DEF_FIELD, _join(scope, name.text), _with(descs, name.text, SCIP_SUFFIX_TERM), name, first)
        self._field_tail(inside)
        self._close(index, first)

    def _map_field(mut self, scope: String, descs: List[ScipDescriptor], first: Token) raises:
        comptime inside = "a map field"
        var index = len(self.out.definitions)
        _ = self._next(inside)  # map
        _ = self._punct("<", inside)
        self._type_name(scope, index, inside)
        _ = self._punct(",", inside)
        self._type_name(scope, index, inside)
        _ = self._punct(">", inside)
        var name = self._ident(inside)
        _ = self._define(DEF_FIELD, _join(scope, name.text), _with(descs, name.text, SCIP_SUFFIX_TERM), name, first)
        self._field_tail(inside)
        self._close(index, first)

    def _group(mut self, scope: String, descs: List[ScipDescriptor], first: Token) raises:
        """A proto2 group: the message it declares (its implicit field is
        not a definition here)."""
        comptime inside = "a group"
        _ = self._next(inside)  # group
        var name = self._ident(inside)
        var full = _join(scope, name.text)
        var own = _with(descs, name.text, SCIP_SUFFIX_TYPE)
        var index = self._define(DEF_MESSAGE, full, own.copy(), name, first)
        _ = self._punct("=", inside)
        _ = self._number(inside)
        if self._peek(inside).is_punct("["):
            self._skip_balanced(inside)
        self._message_body(full, own, "group " + name.text)
        self._close(index, first)

    def _message(mut self, scope: String, descs: List[ScipDescriptor]) raises:
        var first = self._next("a message")  # message
        var name = self._ident("a message")
        var full = _join(scope, name.text)
        var own = _with(descs, name.text, SCIP_SUFFIX_TYPE)
        var index = self._define(DEF_MESSAGE, full, own.copy(), name, first)
        self._message_body(full, own, "message " + name.text)
        self._close(index, first)

    def _message_body(mut self, full: String, own: List[ScipDescriptor], what: String) raises:
        _ = self._punct("{", what)
        while True:
            _ = self._peek(what)
            self._skip_visibility()
            var t = self._peek(what)
            if t.is_punct("}"):
                _ = self._next(what)
                return
            if t.is_punct(";"):
                _ = self._next(what)
            elif t.is_word("message"):
                self._message(full, own)
            elif t.is_word("enum"):
                self._enum(full, own)
            elif t.is_word("extend"):
                self._extend(full, own)
            elif t.is_word("option") or t.is_word("reserved") or t.is_word("extensions"):
                self._skip_balanced(what)
            elif t.is_word("oneof"):
                self._oneof(full, own)
            else:
                self._field(full, own)

    def _oneof(mut self, full: String, own: List[ScipDescriptor]) raises:
        """A oneof's fields, which are fields of its message."""
        _ = self._next("a oneof")  # oneof
        var name = self._ident("a oneof")
        var what = "oneof " + name.text
        _ = self._punct("{", what)
        while True:
            var t = self._peek(what)
            if t.is_punct("}"):
                _ = self._next(what)
                return
            if t.is_punct(";"):
                _ = self._next(what)
            elif t.is_word("option"):
                self._skip_balanced(what)
            else:
                self._field(full, own)

    def _enum(mut self, scope: String, descs: List[ScipDescriptor]) raises:
        var first = self._next("an enum")  # enum
        var name = self._ident("an enum")
        var own = _with(descs, name.text, SCIP_SUFFIX_TYPE)
        var index = self._define(DEF_ENUM, _join(scope, name.text), own.copy(), name, first)
        var what = "enum " + name.text
        _ = self._punct("{", what)
        while True:
            var t = self._peek(what)
            if t.is_punct("}"):
                _ = self._next(what)
                break
            if t.is_punct(";"):
                _ = self._next(what)
            elif t.is_word("option") or t.is_word("reserved"):
                self._skip_balanced(what)
            else:
                var value = self._ident(what)
                # An enum value is its enum's sibling in protoc's scopes.
                var v = self._define(
                    DEF_ENUM_VALUE,
                    _join(scope, value.text),
                    _with(own, value.text, SCIP_SUFFIX_TERM),
                    value,
                    value,
                )
                _ = self._punct("=", what)
                if self._peek(what).is_punct("-"):
                    _ = self._next(what)
                _ = self._number(what)
                if self._peek(what).is_punct("["):
                    self._skip_balanced(what)
                _ = self._punct(";", what)
                self._close(v, value)
        self._close(index, first)

    def _service(mut self, scope: String, descs: List[ScipDescriptor]) raises:
        var first = self._next("a service")  # service
        var name = self._ident("a service")
        var full = _join(scope, name.text)
        var own = _with(descs, name.text, SCIP_SUFFIX_TYPE)
        var index = self._define(DEF_SERVICE, full, own.copy(), name, first)
        var what = "service " + name.text
        _ = self._punct("{", what)
        while True:
            var t = self._peek(what)
            if t.is_punct("}"):
                _ = self._next(what)
                break
            if t.is_punct(";"):
                _ = self._next(what)
            elif t.is_word("option"):
                self._skip_balanced(what)
            elif t.is_word("rpc"):
                self._method(full, own)
            else:
                raise self._unexpected(t, "`rpc`, `option` or `}` in " + what)
        self._close(index, first)

    def _method(mut self, service: String, own: List[ScipDescriptor]) raises:
        var first = self._next("a method")  # rpc
        var name = self._ident("a method")
        var what = "method " + name.text
        var index = self._define(
            DEF_METHOD, _join(service, name.text), _with(own, name.text, SCIP_SUFFIX_METHOD), name, first
        )
        for i in range(2):
            if i == 1:
                var r = self._ident(what)
                if r.text != "returns":
                    raise self._unexpected(r, "`returns`")
            _ = self._punct("(", what)
            if self._peek(what).is_word("stream"):
                var after = self._peek_at(1)
                if after and not after.value().is_punct(")"):
                    _ = self._next(what)
            self._type_name(service, -1, what)
            _ = self._punct(")", what)
        var t = self._next(what)
        if t.is_punct("{"):
            while True:
                var u = self._peek(what)
                if u.is_punct("}"):
                    _ = self._next(what)
                    break
                if u.is_punct(";"):
                    _ = self._next(what)
                elif u.is_word("option"):
                    self._skip_balanced(what)
                else:
                    raise self._unexpected(u, "`option` or `}` in " + what)
        elif not t.is_punct(";"):
            raise self._unexpected(t, "`;` or `{`")
        self._close(index, first)

    def _extend(mut self, scope: String, descs: List[ScipDescriptor]) raises:
        """An `extend` block: its extendee is a type name, and its fields are
        defined in the block's scope."""
        comptime what = "an extend block"
        _ = self._next(what)  # extend
        self._type_name(scope, -1, what)
        _ = self._punct("{", what)
        while True:
            var t = self._peek(what)
            if t.is_punct("}"):
                _ = self._next(what)
                return
            if t.is_punct(";"):
                _ = self._next(what)
            else:
                self._field(scope, descs)

    # ---- the file --------------------------------------------------------

    def _find_package(mut self) raises:
        """The package, from the one `package` statement at the top level
        wherever it is, since every full name of the file holds it."""
        var depth = 0
        var found = False
        var i = 0
        var n = len(self.tokens)
        while i < n:
            var t = self.tokens[i].copy()
            if _is_open(t):
                depth += 1
            elif _is_close(t):
                depth -= 1
            elif depth == 0 and t.is_word("package") and (i == 0 or self.tokens[i - 1].is_punct(";") or self.tokens[i - 1].is_punct("}")):
                if found:
                    raise syntax_error(self.path, t.line, t.start, "a second package statement")
                found = True
                var j = i + 1
                var name = String()
                while j < n and (self.tokens[j].kind == TOKEN_IDENT or self.tokens[j].is_punct(".")):
                    name += self.tokens[j].text
                    j += 1
                self.out.package = name
            i += 1
        if found:
            var parts = self.out.package.split(".")
            for k in range(len(parts)):
                self.package_descs.append(ScipDescriptor(String(parts[k]), SCIP_SUFFIX_NAMESPACE))

    def _package_statement(mut self) raises:
        comptime what = "the package statement"
        _ = self._next(what)  # package
        _ = self._ident(what)
        while self._peek(what).is_punct("."):
            _ = self._next(what)
            _ = self._ident(what)
        _ = self._punct(";", what)

    def _import(mut self) raises:
        comptime what = "an import"
        _ = self._next(what)  # import
        var public = False
        var types = True
        var t = self._peek(what)
        if t.is_word("public") or t.is_word("weak") or t.is_word("option"):
            public = t.text == "public"
            types = t.text != "option"
            _ = self._next(what)
        var s = self._next(what)
        if s.kind != TOKEN_STRING:
            raise self._unexpected(s, "the imported path")
        _ = self._punct(";", what)
        self.out.imports.append(Import(s.text, public, types, token_range(s, s)))

    def parse(mut self) raises:
        self._find_package()
        var pkg = self.out.package
        var descs = self.package_descs.copy()
        while not self._at_end():
            self._skip_visibility()
            var t = self.tokens[self.pos].copy()
            if t.is_punct(";"):
                _ = self._next("the file")
            elif t.is_word("syntax") or t.is_word("edition") or t.is_word("option"):
                self._skip_balanced("a statement")
            elif t.is_word("package"):
                self._package_statement()
            elif t.is_word("import"):
                self._import()
            elif t.is_word("message"):
                self._message(pkg, descs)
            elif t.is_word("enum"):
                self._enum(pkg, descs)
            elif t.is_word("service"):
                self._service(pkg, descs)
            elif t.is_word("extend"):
                self._extend(pkg, descs)
            else:
                raise self._unexpected(t, "a top-level statement")


def parse_proto(path: String, text: String) raises -> ParsedFile:
    """The package, imports, definitions and type names of `text`, the
    `.proto` file at `path`.

    Raises:
        An Error beginning `SCIP_PROTO_SYNTAX` naming the file, the line and
        the column where it stops parsing.
    """
    var p = _Parser(path, lex(path, text))
    p.parse()
    var out = ParsedFile()
    swap(out, p.out)
    return out^
