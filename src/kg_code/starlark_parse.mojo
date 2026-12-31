"""The Starlark parser of the build-file indexer: what a BUCK, RULES or
`.bzl` file declares, read from its syntax alone (nothing is evaluated).

`parse_starlark(text)` parses the whole file with Starlark's grammar (and
Buck2's type annotations on parameters, return types and assignments) and keeps, from
its top-level statements:

- each `load(...)`: the module as written, and each symbol it loads with
  the name it is bound to here (`load(":defs.bzl", "a", b = "c")` binds
  `a` to `a` and `b` to `c`);
- each call statement whose function is a plain name and which has a
  `name = "<string>"` argument: a target, with the function (its rule or
  macro), the name, and the strings of its `srcs` and `test_srcs` that are
  written as list literals (`["a", "b"]`, also joined with `+` to other
  values such as a `glob(...)`, whose own strings are not taken);
- each `def`: its name, a signature of its parameter names
  (`def f(a, b, *args, **kwargs)`; defaults and types are left out) and the
  first line of its docstring;
- each `<name> = rule(...)` assignment: a rule, with the string of its
  `doc` argument.

Statements inside a `def`, an `if` or a `for` are parsed but give nothing.

A syntax error does not stop the file. The top-level statement it is in is
left out (a statement already kept on its line stays) and parsing goes on
at the next statement: the first name, after the error, that starts a
line in column 0 when the lexer is outside brackets and strings; when the
lexer has no such line (a bracket left open, a string not closed), the
next line of the text, after the statement's first, that starts with a
name in column 0. Each error is a `StarlarkSyntaxError` with the line and
column of the token it was found at, so a file's error count is the
number of top-level statements left out (a statement that starts on a
line inside the open bracket or string of an earlier error counts too).
"""

from .starlark_lex import (
    StarlarkToken,
    TOK_DEDENT,
    TOK_EOF,
    TOK_ERROR,
    TOK_INDENT,
    TOK_NAME,
    TOK_NEWLINE,
    TOK_NUMBER,
    TOK_OP,
    TOK_STRING,
    is_starlark_name_start,
    starlark_tokens,
)
from .text_scan import split_lines

# The Starlark keywords, each between spaces.
comptime _KEYWORDS = " and break continue def elif else for if in lambda load not or pass return "
# The assignment operators, each between spaces.
comptime _ASSIGN = " = += -= *= /= //= %= &= |= ^= <<= >>= "
# The operators that start an expression, each between spaces.
comptime _STARTS = " ( [ { - + ~ "

# What an expression is, as far as the index needs to know.
comptime _E_OTHER = 0
comptime _E_NAME = 1
comptime _E_STRING = 2
comptime _E_LIST = 3
comptime _E_CALL = 4
comptime _E_PLUS = 5


@fieldwise_init
struct StarlarkSyntaxError(Copyable, Movable):
    """A syntax error: the 1-based line and column of the token it was
    found at, and what was expected there."""

    var line: Int
    var column: Int
    var message: String


@fieldwise_init
struct StarlarkLoad(Copyable, Movable):
    """A `load` statement: its module as written, its line, and each symbol
    it loads (`symbols`) with the name it is bound to (`locals`)."""

    var module: String
    var line: Int
    var symbols: List[String]
    var locals: List[String]


@fieldwise_init
struct StarlarkTarget(Copyable, Movable):
    """A top-level call with a `name`: the function called (`rule`), the
    name, its line, and the literal strings of `srcs` and `test_srcs`."""

    var rule: String
    var name: String
    var line: Int
    var srcs: List[String]
    var test_srcs: List[String]


@fieldwise_init
struct StarlarkDef(Copyable, Movable):
    """A top-level `def`: its name, line, signature and docstring's first
    line (empty when it has none)."""

    var name: String
    var line: Int
    var signature: String
    var summary: String


@fieldwise_init
struct StarlarkRule(Copyable, Movable):
    """A top-level `<name> = rule(...)`: the name, its line, and its `doc`
    string (empty when it has none)."""

    var name: String
    var line: Int
    var doc: String


@fieldwise_init
struct StarlarkFile(Copyable, Movable):
    """What one file declares (see the module header), each list in source
    order, and its syntax errors."""

    var loads: List[StarlarkLoad]
    var targets: List[StarlarkTarget]
    var defs: List[StarlarkDef]
    var rules: List[StarlarkRule]
    var errors: List[StarlarkSyntaxError]


@fieldwise_init
struct _Expr(Copyable, Movable):
    """An expression, as far as the index reads it: its kind, the name, the
    string's value or the called name (`text`), the items of a list or the
    two sides of a `+` (`items`), and a call's keyword arguments."""

    var kind: Int
    var text: String
    var items: List[Int]
    var keys: List[String]
    var values: List[Int]


def _listed(words: String, word: String) -> Bool:
    """Whether `word` is one of the space-separated `words`."""
    return words.find(" " + word + " ").or_else(-1) >= 0


def _summary(doc: String) -> String:
    """The first non-blank line of a docstring, without its surrounding
    spaces."""
    var lines = split_lines(doc)
    for i in range(len(lines)):
        var s = String(lines[i].strip())
        if s.byte_length() > 0:
            return s
    return String("")


struct _Parser:
    var toks: List[StarlarkToken]
    var pos: Int
    var exprs: List[_Expr]
    # The offset of the top-level statement being parsed, and the position
    # of the last error.
    var stmt_offset: Int
    var err_line: Int
    var err_col: Int

    def __init__(out self, var toks: List[StarlarkToken]):
        self.toks = toks^
        self.pos = 0
        self.exprs = List[_Expr]()
        self.stmt_offset = 0
        self.err_line = 0
        self.err_col = 0

    # Looking at tokens.

    def kind(self) -> Int:
        return self.toks[self.pos].kind

    def text(self) -> String:
        return self.toks[self.pos].text

    def is_op(self, op: String) -> Bool:
        return self.toks[self.pos].kind == TOK_OP and self.toks[self.pos].text == op

    def is_kw(self, word: String) -> Bool:
        return self.toks[self.pos].kind == TOK_NAME and self.toks[self.pos].text == word

    def next_is_op(self, op: String) -> Bool:
        """Whether the token after the current one is the operator `op`
        (the current one is never the last: that is `EOF` or `ERROR`, which
        no caller looks past)."""
        ref t = self.toks[self.pos + 1]
        return t.kind == TOK_OP and t.text == op

    def fail_at(mut self, line: Int, col: Int, msg: String) -> Error:
        self.err_line = line
        self.err_col = col + 1
        return Error(msg)

    def fail(mut self, what: String) -> Error:
        """The error of finding the current token where `what` was
        expected; at an `ERROR` token, the lexer's message."""
        var t = self.toks[self.pos].copy()
        var msg = t.text
        if t.kind != TOK_ERROR:
            var found: String
            if t.kind == TOK_NAME or t.kind == TOK_OP:
                found = "`" + t.text + "`"
            else:
                var names: List[String] = [
                    "",
                    "a number",
                    "a string",
                    "",
                    "the end of the line",
                    "an indented line",
                    "the end of a block",
                    "the end of the file",
                ]
                found = names[t.kind]
            msg = "expected " + what + ", found " + found
        return self.fail_at(t.line, t.col, msg)

    def expect_op(mut self, op: String) raises:
        if not self.is_op(op):
            raise self.fail("`" + op + "`")
        self.pos += 1

    def expect_kw(mut self, word: String) raises:
        if not self.is_kw(word):
            raise self.fail("`" + word + "`")
        self.pos += 1

    def expect_kind(mut self, kind: Int, what: String) raises:
        if self.kind() != kind:
            raise self.fail(what)
        self.pos += 1

    def expect_name(mut self, what: String) raises -> String:
        if self.kind() != TOK_NAME or _listed(_KEYWORDS, self.text()):
            raise self.fail(what)
        self.pos += 1
        return self.toks[self.pos - 1].text

    def expect_string(mut self, what: String) raises -> String:
        self.expect_kind(TOK_STRING, what)
        return self.toks[self.pos - 1].text

    def make(mut self, kind: Int, text: String = String("")) -> Int:
        self.exprs.append(_Expr(kind, text, List[Int](), List[String](), List[Int]()))
        return len(self.exprs) - 1

    # Statements.

    def parse_file(mut self, mut f: StarlarkFile) raises:
        while self.kind() != TOK_EOF:
            self.stmt_offset = self.toks[self.pos].offset
            self.statement(f, True)

    def statement(mut self, mut f: StarlarkFile, top: Bool) raises:
        if self.is_kw("def"):
            self.def_statement(f, top)
        elif self.is_kw("if"):
            self.pos += 1
            _ = self.test(True)
            self.expect_op(":")
            _ = self.suite(f)
            while self.is_kw("elif"):
                self.pos += 1
                _ = self.test(True)
                self.expect_op(":")
                _ = self.suite(f)
            if self.is_kw("else"):
                self.pos += 1
                self.expect_op(":")
                _ = self.suite(f)
        elif self.is_kw("for"):
            self.pos += 1
            self.loop_variables()
            self.expect_kw("in")
            _ = self.expression()
            self.expect_op(":")
            _ = self.suite(f)
        else:
            self.simple_line(f, top)

    def simple_line(mut self, mut f: StarlarkFile, top: Bool) raises:
        """Small statements separated by `;`, then the end of the line."""
        while True:
            self.small_statement(f, top)
            if not self.is_op(";"):
                break
            self.pos += 1
            if self.kind() == TOK_NEWLINE:
                break
        self.expect_kind(TOK_NEWLINE, "the end of the line")

    def small_statement(mut self, mut f: StarlarkFile, top: Bool) raises:
        if self.is_kw("return"):
            self.pos += 1
            if self.starts_test():
                _ = self.expression()
            return
        if self.is_kw("pass") or self.is_kw("break") or self.is_kw("continue"):
            self.pos += 1
            return
        if self.is_kw("load"):
            self.load(f, top)
            return
        var line = self.toks[self.pos].line
        var e = self.expression()
        if self.is_op(":"):
            # A type annotation of the assigned name (`x: int = 1`).
            self.pos += 1
            _ = self.test(True)
        if self.kind() == TOK_OP and _listed(_ASSIGN, self.text()):
            var plain = self.text() == "="
            self.pos += 1
            var rhs = self.expression()
            ref r = self.exprs[rhs]
            if top and plain and self.exprs[e].kind == _E_NAME and r.kind == _E_CALL and r.text == "rule":
                f.rules.append(StarlarkRule(self.exprs[e].text, line, self.keyword_string(rhs, "doc")))
            return
        ref c = self.exprs[e]
        if top and c.kind == _E_CALL and c.text.byte_length() > 0:
            var name = self.keyword_string(e, "name")
            if name.byte_length() > 0:
                var srcs = self.strings_of(self.keyword(e, "srcs"))
                var test_srcs = self.strings_of(self.keyword(e, "test_srcs"))
                f.targets.append(StarlarkTarget(c.text, name, line, srcs^, test_srcs^))

    def load(mut self, mut f: StarlarkFile, top: Bool) raises:
        var line = self.toks[self.pos].line
        var col = self.toks[self.pos].col
        self.pos += 1
        self.expect_op("(")
        var module = self.expect_string("the module to load, a string")
        var symbols = List[String]()
        var locals = List[String]()
        while self.is_op(","):
            self.pos += 1
            if self.is_op(")"):
                break
            var local = String("")
            if self.kind() == TOK_NAME and self.next_is_op("="):
                local = self.text()
                self.pos += 2
            var symbol = self.expect_string("a symbol to load, a string")
            symbols.append(symbol)
            locals.append(symbol if local.byte_length() == 0 else local)
        self.expect_op(")")
        if len(symbols) == 0:
            raise self.fail_at(line, col, "load of " + module + " loads no symbol")
        if top:
            f.loads.append(StarlarkLoad(module, line, symbols^, locals^))

    def def_statement(mut self, mut f: StarlarkFile, top: Bool) raises:
        var line = self.toks[self.pos].line
        self.pos += 1
        var name = self.expect_name("the name of the function")
        self.expect_op("(")
        var signature = "def " + name + "(" + self.parameters(")") + ")"
        self.expect_op(")")
        if self.is_op("->"):
            self.pos += 1
            _ = self.test(True)
        self.expect_op(":")
        var summary = self.suite(f)
        if top:
            f.defs.append(StarlarkDef(name, line, signature, summary))

    def parameters(mut self, close: String) raises -> String:
        """The parameters of a `def` (`close` is `)`, and a parameter may
        have a type) or of a `lambda` (`close` is `:`), up to `close`, which
        is left; their names, joined with `, `."""
        var names = String("")
        while not self.is_op(close):
            var param = String("")
            if self.is_op("*") or self.is_op("**"):
                param = self.text()
                self.pos += 1
            # A bare `*` ends the positional parameters and has no name.
            if param != "*" or not (self.is_op(",") or self.is_op(close)):
                param += self.expect_name("a parameter name")
            if close == ")" and self.is_op(":"):
                self.pos += 1
                _ = self.test(True)
            if self.is_op("="):
                self.pos += 1
                _ = self.test(True)
            names += (", " if names.byte_length() > 0 else "") + param
            if not self.is_op(","):
                break
            self.pos += 1
        return names^

    def suite(mut self, mut f: StarlarkFile) raises -> String:
        """The body of a `def`, `if`, `else` or `for`: the rest of the line,
        or an indented block. Returns the docstring's first line: of a block
        whose first statement is a string alone, else empty."""
        if self.kind() != TOK_NEWLINE:
            self.simple_line(f, False)
            return String("")
        self.pos += 1
        self.expect_kind(TOK_INDENT, "an indented line")
        var doc = String("")
        if self.kind() == TOK_STRING and self.toks[self.pos + 1].kind == TOK_NEWLINE:
            doc = _summary(self.text())
        while self.kind() != TOK_DEDENT:
            self.statement(f, False)
        self.pos += 1
        return doc^

    def loop_variables(mut self) raises:
        _ = self.primary()
        while self.is_op(","):
            self.pos += 1
            if self.is_kw("in"):
                break
            _ = self.primary()

    # Expressions.

    def starts_test(self) -> Bool:
        """Whether the current token can start an expression."""
        var k = self.kind()
        if k == TOK_NAME:
            var t = self.text()
            return not _listed(_KEYWORDS, t) or t == "not" or t == "lambda"
        if k == TOK_OP:
            return _listed(_STARTS, self.text())
        return k == TOK_NUMBER or k == TOK_STRING

    def expression(mut self) raises -> Int:
        """A test, or several separated by commas (a tuple)."""
        var e = self.test(True)
        if not self.is_op(","):
            return e
        while self.is_op(","):
            self.pos += 1
            if not self.starts_test():
                break
            _ = self.test(True)
        return self.make(_E_OTHER)

    def test(mut self, cond: Bool) raises -> Int:
        """A lambda, or a binary expression and, with `cond`, an `x if c
        else y` (a comprehension's clauses take no `if ... else`)."""
        if self.is_kw("lambda"):
            self.pos += 1
            _ = self.parameters(":")
            self.expect_op(":")
            _ = self.test(cond)
            return self.make(_E_OTHER)
        var e = self.binary(1)
        if cond and self.is_kw("if"):
            self.pos += 1
            _ = self.binary(1)
            self.expect_kw("else")
            _ = self.test(True)
            return self.make(_E_OTHER)
        return e

    def precedence(self) -> Int:
        """The precedence of the binary operator at the current token (a
        higher one binds tighter), 0 when it is none (every caller asks for
        at least 1)."""
        var k = self.kind()
        var t = self.text()
        if k == TOK_NAME:
            if t == "or":
                return 1
            if t == "and":
                return 2
            if t == "in" or (t == "not" and self.toks[self.pos + 1].text == "in"):
                return 4
            return 0
        if k != TOK_OP:
            return 0
        if _listed(" == != < > <= >= ", t):
            return 4
        if t == "|":
            return 5
        if t == "^":
            return 6
        if t == "&":
            return 7
        if t == "<<" or t == ">>":
            return 8
        if t == "+" or t == "-":
            return 9
        if _listed(" * / // % ", t):
            return 10
        return 0

    def binary(mut self, min_prec: Int) raises -> Int:
        var left: Int
        if self.is_kw("not"):
            # `not` binds looser than a comparison: `not a == b` is
            # `not (a == b)`.
            self.pos += 1
            _ = self.binary(4)
            left = self.make(_E_OTHER)
        else:
            left = self.unary()
        while True:
            var prec = self.precedence()
            if prec < min_prec:
                return left
            var op = self.text()
            self.pos += 2 if op == "not" else 1
            var right = self.binary(prec + 1)
            if op == "+":
                var plus = self.make(_E_PLUS)
                self.exprs[plus].items = [left, right]
                left = plus
            else:
                left = self.make(_E_OTHER)

    def unary(mut self) raises -> Int:
        if self.is_op("-") or self.is_op("+") or self.is_op("~"):
            self.pos += 1
            _ = self.unary()
            return self.make(_E_OTHER)
        return self.primary()

    def primary(mut self) raises -> Int:
        """An operand and its suffixes: `.name`, a call, an index or a
        slice."""
        var e = self.operand()
        while True:
            if self.is_op("."):
                self.pos += 1
                _ = self.expect_name("an attribute name")
                e = self.make(_E_OTHER)
            elif self.is_op("("):
                e = self.call(e)
            elif self.is_op("["):
                self.pos += 1
                if not self.is_op(":"):
                    _ = self.expression()
                if self.is_op(":"):
                    self.pos += 1
                    if not self.is_op(":") and not self.is_op("]"):
                        _ = self.test(True)
                    if self.is_op(":"):
                        self.pos += 1
                        if not self.is_op("]"):
                            _ = self.test(True)
                self.expect_op("]")
                e = self.make(_E_OTHER)
            else:
                return e

    def call(mut self, callee: Int) raises -> Int:
        """The arguments of a call of `callee`, from its `(`."""
        var name = self.exprs[callee].text if self.exprs[callee].kind == _E_NAME else String("")
        self.pos += 1
        var keys = List[String]()
        var values = List[Int]()
        while not self.is_op(")"):
            if self.is_op("*") or self.is_op("**"):
                self.pos += 1
                _ = self.test(True)
            elif self.kind() == TOK_NAME and self.next_is_op("="):
                keys.append(self.text())
                self.pos += 2
                values.append(self.test(True))
            else:
                _ = self.test(True)
            if not self.is_op(","):
                break
            self.pos += 1
        self.expect_op(")")
        var e = self.make(_E_CALL, name)
        self.exprs[e].keys = keys^
        self.exprs[e].values = values^
        return e

    def operand(mut self) raises -> Int:
        var k = self.kind()
        var text = self.text()
        if k == TOK_NAME and not _listed(_KEYWORDS, text):
            self.pos += 1
            return self.make(_E_NAME, text)
        if k == TOK_NUMBER:
            self.pos += 1
            return self.make(_E_OTHER)
        if k == TOK_STRING:
            self.pos += 1
            return self.make(_E_STRING, text)
        if self.is_op("("):
            self.pos += 1
            if self.is_op(")"):
                self.pos += 1
                return self.make(_E_OTHER)
            var e = self.expression()
            self.expect_op(")")
            return e
        if self.is_op("["):
            return self.list_expr()
        if self.is_op("{"):
            return self.dict_expr()
        raise self.fail("an expression")

    def list_expr(mut self) raises -> Int:
        """A list, from its `[`: its items, or a comprehension."""
        self.pos += 1
        var items = List[Int]()
        if not self.is_op("]"):
            items.append(self.test(True))
            if self.is_kw("for"):
                self.comprehension()
                self.expect_op("]")
                return self.make(_E_OTHER)
            while self.is_op(","):
                self.pos += 1
                if self.is_op("]"):
                    break
                items.append(self.test(True))
        self.expect_op("]")
        var e = self.make(_E_LIST)
        self.exprs[e].items = items^
        return e

    def dict_expr(mut self) raises -> Int:
        """A dict, from its `{`: its entries, or a comprehension."""
        self.pos += 1
        if not self.is_op("}"):
            self.entry()
            if self.is_kw("for"):
                self.comprehension()
            else:
                while self.is_op(","):
                    self.pos += 1
                    if self.is_op("}"):
                        break
                    self.entry()
        self.expect_op("}")
        return self.make(_E_OTHER)

    def entry(mut self) raises:
        _ = self.test(True)
        self.expect_op(":")
        _ = self.test(True)

    def comprehension(mut self) raises:
        """The `for` and `if` clauses of a comprehension."""
        while True:
            if self.is_kw("for"):
                self.pos += 1
                self.loop_variables()
                self.expect_kw("in")
                _ = self.test(False)
            elif self.is_kw("if"):
                self.pos += 1
                _ = self.test(False)
            else:
                return

    # What the index reads of an expression.

    def keyword(self, call: Int, key: String) -> Int:
        """The value of the keyword argument `key` of `call`, or -1."""
        ref c = self.exprs[call]
        for i in range(len(c.keys)):
            if c.keys[i] == key:
                return c.values[i]
        return -1

    def keyword_string(self, call: Int, key: String) -> String:
        """The keyword argument `key` of `call` when it is a string, else
        empty."""
        var v = self.keyword(call, key)
        if v >= 0 and self.exprs[v].kind == _E_STRING:
            return self.exprs[v].text
        return String("")

    def strings_of(self, e: Int) -> List[String]:
        """The strings of the list literals of `e`: of `e` itself, or of the
        sides of a `+`."""
        var out = List[String]()
        if e < 0:
            return out^
        ref x = self.exprs[e]
        if x.kind == _E_LIST:
            for i in range(len(x.items)):
                if self.exprs[x.items[i]].kind == _E_STRING:
                    out.append(self.exprs[x.items[i]].text)
        elif x.kind == _E_PLUS:
            out = self.strings_of(x.items[0])
            out.extend(self.strings_of(x.items[1]))
        return out^


def _resume_offset(text: String, p: _Parser) -> Int:
    """Where parsing goes on after the error `p` stopped at, or -1 (see
    the module header)."""
    for k in range(p.pos + 1, len(p.toks)):
        ref t = p.toks[k]
        ref before = p.toks[k - 1]
        var after_line = before.kind == TOK_NEWLINE or before.kind == TOK_DEDENT
        # `elif` and `else` go on the statement of the error.
        var goes_on = t.text == "elif" or t.text == "else"
        if t.kind == TOK_NAME and t.col == 0 and after_line and not goes_on:
            return t.offset
    var b = text.as_bytes()
    var offset = p.stmt_offset
    var i = text.find("\n", offset).or_else(-1)
    while i >= 0:
        if i + 1 < len(b) and is_starlark_name_start(b[i + 1]):
            return i + 1
        i = text.find("\n", i + 1).or_else(-1)
    return -1


def parse_starlark(text: String) -> StarlarkFile:
    """What the Starlark file `text` declares, and its syntax errors (see
    the module header)."""
    var f = StarlarkFile(
        List[StarlarkLoad](),
        List[StarlarkTarget](),
        List[StarlarkDef](),
        List[StarlarkRule](),
        List[StarlarkSyntaxError](),
    )
    var start = 0
    while start >= 0:
        var p = _Parser(starlark_tokens(text, start))
        try:
            p.parse_file(f)
            start = -1
        except e:
            f.errors.append(StarlarkSyntaxError(p.err_line, p.err_col, String(e)))
            start = _resume_offset(text, p)
    return f^
