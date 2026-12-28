# =============================================================================
# scopes -- the lexical scopes of a Zig file, for the reference resolver.
# =============================================================================
#
# Private to the package. After the definitions parser read a file, its
# tokens are split into nested regions, each a token range:
#
#   file        every token; its names are the file's declarations
#   container   a container literal's braces; its names are the
#               declarations among its members
#   block       any other braces (a body, a block, an initializer); its
#               names are its local `const` and `var` (each of a
#               destructuring `const a, var b = ...` too) and its local
#               containers
#   params      a function's parameter list through the end of its body (a
#               function type's: through its `)`); its names are the
#               parameters
#   capture     a payload `|a, *b|` after `if`, `while`, `for`, `catch`,
#               `else`, `errdefer` or `=>`, through the block that follows
#               it (or, with no block, through its statement or prong: to
#               its `;` or `,`, the bracket closing around it or the `}` of
#               a block ending it); its names are the payload's
#
# A name is looked up from the innermost region holding it outwards. A
# binding (a parameter, a local that is not a container, a payload) is no
# definition: a name it answers is not a reference. The tokens that only
# name something here (a definition's name, a binding's name, a label, a
# `break :label` or `continue :label`, and an `asm` operand's `[name]`) are
# marked, so the resolver does not
# read them as uses. Nothing here refuses text: the parser already refused text it
# cannot read, and every walk stays inside the brackets the lexer matched.

from .definitions import (
    ZIG_CONST,
    ZIG_ENUM,
    ZIG_ERROR_SET,
    ZIG_FN,
    ZIG_OPAQUE,
    ZIG_STRUCT,
    ZIG_UNION,
    ZIG_VAR,
    _Parser,
)
from .lexer import _TK_DOC_COMMENT, _TK_PUNCT

comptime _R_FILE: Int = 0
comptime _R_CONTAINER: Int = 1
comptime _R_BLOCK: Int = 2
comptime _R_PARAMS: Int = 3
comptime _R_CAPTURE: Int = 4

comptime _B_PARAM: Int = 1
comptime _B_LOCAL: Int = 2
comptime _B_CAPTURE: Int = 3


@fieldwise_init
struct _Binding(Copyable, Movable, ImplicitlyCopyable):
    """A name a region binds that is no definition.

    Fields:
        kind: Which `_B_*` it is.
        tok: Its name token.
        type_start: The first token of its declared type, -1 when none.
        type_end: Just past the last token of its type.
        value_start: The first token of a local's value, -1 when none.
        value_end: Just past the last token of the value.
    """

    var kind: Int
    var tok: Int
    var type_start: Int
    var type_end: Int
    var value_start: Int
    var value_end: Int


struct _Region(Copyable, Movable):
    """One scope: its kind, its token range `[open, close]`, the region
    holding it (-1 for the file), the enclosing symbol of a container's
    members (empty for the file and for a region that is no container),
    the definitions whose names stand directly in it and its bindings."""

    var kind: Int
    var open: Int
    var close: Int
    var parent: Int
    var symbol: String
    var defs: List[Int]
    var bindings: List[_Binding]

    def __init__(out self, kind: Int, open: Int, close: Int, parent: Int, var symbol: String):
        self.kind = kind
        self.open = open
        self.close = close
        self.parent = parent
        self.symbol = symbol^
        self.defs = List[Int]()
        self.bindings = List[_Binding]()


def _is_decl_kind(kind: Int) -> Bool:
    """Whether a definition of `kind` is a declaration a bare name can
    reach: not a field, enum member, error name, test or usingnamespace."""
    return (
        kind == ZIG_FN
        or kind == ZIG_STRUCT
        or kind == ZIG_ENUM
        or kind == ZIG_UNION
        or kind == ZIG_OPAQUE
        or kind == ZIG_ERROR_SET
        or kind == ZIG_CONST
        or kind == ZIG_VAR
    )


struct _Scopes(Copyable, Movable):
    """The regions of one file.

    Fields:
        regions: Every region; the file is region 0.
        region_of: For each token, the innermost region holding it.
        not_ref: For each token, whether it only names something (a
            definition, a binding or a label) and is no use of a name.
    """

    var regions: List[_Region]
    var region_of: List[Int]
    var not_ref: List[Bool]

    def __init__(out self, p: _Parser) raises:
        var n = len(p.toks)
        self.regions = List[_Region]()
        self.regions.append(_Region(_R_FILE, -1, n, -1, String()))
        self.region_of = List[Int](length=n, fill=0)
        self.not_ref = List[Bool](length=n, fill=False)
        for d in range(len(p.defs)):
            var t = p.syntax[d].name_tok
            if p._is_name(t) and p._name(t) == p.defs[d].name:
                self.not_ref[t] = True
        self._walk(p)
        for d in range(len(p.defs)):
            self.regions[self.region_of[p.syntax[d].name_tok]].defs.append(d)

    # ---- the walk ----------------------------------------------------------

    def _push(mut self, mut stack: List[Int], kind: Int, open: Int, close: Int, var symbol: String) -> Int:
        var r = len(self.regions)
        self.regions.append(_Region(kind, open, close, stack[len(stack) - 1], symbol^))
        stack.append(r)
        return r

    def _walk(mut self, p: _Parser) raises:
        var n = len(p.toks)
        var stack: List[Int] = [0]
        # The `(` of each parameter list met so far, and the last token of
        # the region it opens.
        var param_ends = Dict[Int, Int]()
        var i = 0
        while i < n:
            while self.regions[stack[len(stack) - 1]].close < i:
                _ = stack.pop()
            var cur = stack[len(stack) - 1]
            self.region_of[i] = cur
            if p._punct(i, "{"):
                if i in p.containers:
                    self.region_of[i] = self._push(stack, _R_CONTAINER, i, p.partner[i], p.containers[i])
                else:
                    self.region_of[i] = self._push(stack, _R_BLOCK, i, p.partner[i], String())
            elif i in param_ends:
                self.region_of[i] = self._push(stack, _R_PARAMS, i, param_ends[i], String())
                self._params(p, self.region_of[i], i)
            elif p._kw(i, "fn"):
                var j = i + 1
                if p._is_name(j):
                    j += 1
                if p._punct(j, "("):
                    var end = p.partner[j]
                    if j in p.fn_ends:
                        end = p.fn_ends[j]
                    param_ends[j] = end
            elif (p._kw(i, "const") or p._kw(i, "var")) and p._is_name(i + 1) and self.regions[cur].kind == _R_BLOCK:
                # A statement's declaration, or the next one of a
                # destructuring `const a, var b = ...`.
                var starts = p._statement_start(i, self.regions[cur].open + 1) or p._punct(i - 1, ",")
                if starts and not self.not_ref[i + 1]:
                    self._local(p, cur, i + 1)
            elif p._kw(i, "asm"):
                self._asm_operands(p, i)
            elif p._punct(i, "|") and self._opens_capture(p, i):
                i = self._capture(p, stack, cur, i)
            elif p._is_name(i) and p._punct(i + 1, ":") and self._labels(p, i + 2):
                self.not_ref[i] = True
            elif p._punct(i, ":") and (p._kw(i - 1, "break") or p._kw(i - 1, "continue")) and p._is_name(i + 1):
                self.not_ref[i + 1] = True
            i += 1

    def _labels(self, p: _Parser, i: Int) -> Bool:
        """Whether a `name:` before token `i` is a label: `i` is a block, a
        loop or a switch."""
        return (
            p._punct(i, "{")
            or p._kw(i, "while")
            or p._kw(i, "for")
            or p._kw(i, "inline")
            or p._kw(i, "switch")
        )

    def _end_of(self, p: _Parser, start: Int, close: Int, word: String) -> Int:
        """The first `word` at bracket depth 0 from `start`, else `close`."""
        var k = start
        while k < close:
            if p._punct(k, word):
                return k
            k = p._skip(k)
        return close

    def _params(mut self, p: _Parser, r: Int, open: Int):
        """The parameters of the list whose `(` is token `open`."""
        var close = p.partner[open]
        var k = open + 1
        while k < close:
            while k < close and p._kind(k) == _TK_DOC_COMMENT:
                k += 1
            if p._kw(k, "comptime") or p._kw(k, "noalias"):
                k += 1
            var e = self._end_of(p, k, close, ",")
            if p._is_name(k) and p._punct(k + 1, ":"):
                self.regions[r].bindings.append(_Binding(_B_PARAM, k, k + 2, e, -1, -1))
                self.not_ref[k] = True
            k = e + 1

    def _local(mut self, p: _Parser, r: Int, name: Int):
        """A local `const` or `var` whose name is token `name`, in block `r`."""
        var close = self.regions[r].close
        var k = name + 1
        while k < close and not p._punct(k, "=") and not p._punct(k, ";"):
            k = p._skip(k)
        var type_start = -1
        var type_end = -1
        if p._punct(name + 1, ":"):
            type_start = name + 2
            type_end = k
        var value_start = -1
        var value_end = -1
        if p._punct(k, "="):
            value_start = k + 1
            value_end = self._end_of(p, k + 1, close, ";")
        self.regions[r].bindings.append(_Binding(_B_LOCAL, name, type_start, type_end, value_start, value_end))
        self.not_ref[name] = True

    def _asm_operands(mut self, p: _Parser, kw: Int):
        """Marks the operand names `[name]` of the `asm` at token `kw`, which
        name no definition."""
        var j = kw + 1
        if p._kw(j, "volatile"):
            j += 1
        if not p._punct(j, "("):
            return
        for t in range(j + 1, p.partner[j]):
            if p._is_name(t) and p._punct(t - 1, "[") and p._punct(t + 1, "]"):
                self.not_ref[t] = True

    def _opens_capture(self, p: _Parser, i: Int) -> Bool:
        """Whether the `|` at token `i` opens a payload: after `catch`,
        `else`, `errdefer` or `=>`, or after the `)` of an `if`, `while` or
        `for`."""
        if p._kw(i - 1, "catch") or p._kw(i - 1, "else") or p._kw(i - 1, "errdefer") or p._punct(i - 1, "=>"):
            return True
        if not p._punct(i - 1, ")"):
            return False
        var o = p.partner[i - 1]
        return p._kw(o - 1, "if") or p._kw(o - 1, "while") or p._kw(o - 1, "for")

    def _ends_statement(self, p: _Parser, i: Int) -> Bool:
        """Whether token `i`, after a block, begins another statement: it is
        no operator or punctuation (but `}`) and no `else`, `catch`,
        `orelse`, `and` or `or`."""
        if p._punct(i, "}"):
            return True
        return not (
            p._kind(i) == _TK_PUNCT
            or p._kw(i, "else")
            or p._kw(i, "catch")
            or p._kw(i, "orelse")
            or p._kw(i, "and")
            or p._kw(i, "or")
        )

    def _capture(mut self, p: _Parser, mut stack: List[Int], cur: Int, open: Int) -> Int:
        """The payload whose `|` is token `open`; returns its closing `|`."""
        var limit = self.regions[cur].close
        var bar = open + 1
        while bar < limit and not p._punct(bar, "|"):
            bar += 1
        if bar >= limit:
            return open
        var k = bar + 1
        if p._punct(k, ":") and p._punct(k + 1, "("):
            k = p.partner[k + 1] + 1
        var end = k
        if p._punct(k, "{"):
            end = p.partner[k]
        else:
            # No block: the payload's statement or prong, to its `;` or `,`,
            # to just before the bracket that closes around it, or to the `}`
            # of a block that ends it (`|x| switch (x) {...}`).
            while end < limit and not p._punct(end, ";") and not p._punct(end, ","):
                if p.partner[end] >= 0 and p.partner[end] < end:
                    end -= 1
                    break
                if p._punct(end, "{") and self._ends_statement(p, p.partner[end] + 1):
                    end = p.partner[end]
                    break
                end = p._skip(end)
            end = min(end, limit - 1)
        var r = self._push(stack, _R_CAPTURE, open, end, String())
        for t in range(open, bar + 1):
            self.region_of[t] = r
            if p._is_name(t):
                self.regions[r].bindings.append(_Binding(_B_CAPTURE, t, -1, -1, -1, -1))
                self.not_ref[t] = True
        return bar
