# =============================================================================
# imports -- the names a Mojo file's import statements bind.
# =============================================================================
#
# Read from the tokens of each logical line that begins with `import` or
# `from`, wherever it is in the file (an import inside a function binds its
# name for the whole file here):
#
#   import a.b.c          binds `a` to the module `a`
#   import a.b as m       binds `m` to the module `a.b`
#   from a.b import x     binds `x` to member `x` of the module `a.b`
#   from a import x as y  binds `y` to member `x` of the module `a`
#   from a import *       binds every name of the module `a` (a star)
#   from .m import x      a relative module: `.` is the file's own package
#                         (the module itself for an `__init__.mojo`), each
#                         further `.` its parent.
#
# A relative import that climbs above the top package binds its names to no
# module (an empty `module`), so they resolve to nothing.
# =============================================================================

from .lexer import TOKEN_NAME, TOKEN_OP, LogicalLine, Token
from .signature import is_op, is_word, token_text


@fieldwise_init
struct ImportBinding(Copyable, Movable):
    """A name an import statement binds.

    Fields:
        local: The name bound in the file; empty for a star import.
        module: The absolute dotted module it comes from; empty when a
            relative import climbs above the top package.
        member: The member of `module` it is; empty when the name is the
            module itself, `*` for a star import.
        line: The index of the statement's logical line.
        token: The index in that line of the imported member's name, or -1
            (`import a.b`, a star).
    """

    var local: String
    var module: String
    var member: String
    var line: Int
    var token: Int


def _dotted(text: String, tokens: List[Token], start: Int, mut end: Int) -> String:
    """The dotted name `a.b.c` at `start`; `end` is set to the index after
    it. Empty when `start` is not a name."""
    var out = String()
    var i = start
    while i < len(tokens) and tokens[i].kind == TOKEN_NAME:
        out += token_text(text, tokens[i])
        i += 1
        if i + 1 < len(tokens) and is_op(text, tokens[i], ".") and tokens[i + 1].kind == TOKEN_NAME:
            out += "."
            i += 1
        else:
            break
    end = i
    return out^


def _alias(text: String, tokens: List[Token], mut i: Int) -> String:
    """`as NAME` at `i`: the name, with `i` after it; empty when there is no
    `as` (`i` unchanged) or no name after it (`i` after the `as`)."""
    if i >= len(tokens) or not is_word(text, tokens[i], "as"):
        return String()
    i += 1
    if i < len(tokens) and tokens[i].kind == TOKEN_NAME:
        i += 1
        return token_text(text, tokens[i - 1])
    return String()


def _relative(package: List[String], dots: Int, rest: String) -> String:
    """The absolute module of a relative import: `dots` leading dots from
    the `package` parts, then `rest`; empty when it climbs above the top."""
    var keep = len(package) - (dots - 1)
    if keep < 1:
        return String()
    var out = String()
    for k in range(keep):
        if k > 0:
            out += "."
        out += package[k]
    if rest.byte_length() > 0:
        out += "." + rest
    return out^


def _from(text: String, line: LogicalLine, at: Int, package: List[String], mut out: List[ImportBinding]):
    ref tokens = line.tokens
    var n = len(tokens)
    var i = 1
    var dots = 0
    while i < n and tokens[i].kind == TOKEN_OP and (is_op(text, tokens[i], ".") or is_op(text, tokens[i], "...")):
        dots += tokens[i].end - tokens[i].start
        i += 1
    var name = String()
    if i < n and not is_word(text, tokens[i], "import"):
        var end = i
        name = _dotted(text, tokens, i, end)
        i = end
    if i >= n or not is_word(text, tokens[i], "import"):
        return
    var module = name
    if dots > 0:
        module = _relative(package, dots, name)
    elif name.byte_length() == 0:
        return
    i += 1
    if i < n and is_op(text, tokens[i], "*"):
        out.append(ImportBinding(String(), module, String("*"), at, -1))
        return
    while i < n:
        if is_op(text, tokens[i], "(") or is_op(text, tokens[i], ")") or is_op(text, tokens[i], ","):
            i += 1
            continue
        if tokens[i].kind != TOKEN_NAME:
            return
        var member = token_text(text, tokens[i])
        var token = i
        i += 1
        var local = _alias(text, tokens, i)
        if local.byte_length() == 0:
            local = member
        out.append(ImportBinding(local^, module, member^, at, token))


def _import(text: String, line: LogicalLine, at: Int, mut out: List[ImportBinding]):
    ref tokens = line.tokens
    var n = len(tokens)
    var i = 1
    while i < n:
        if is_op(text, tokens[i], ","):
            i += 1
            continue
        var end = i
        var name = _dotted(text, tokens, i, end)
        if name.byte_length() == 0:
            return
        i = end
        var local = _alias(text, tokens, i)
        if local.byte_length() > 0:
            out.append(ImportBinding(local^, name^, String(), at, -1))
        else:
            var top = String(name.split(".")[0])
            out.append(ImportBinding(top.copy(), top^, String(), at, -1))


def is_import(text: String, line: LogicalLine) -> Bool:
    """Whether `line` is an import statement."""
    ref t = line.tokens[0]
    return is_word(text, t, "import") or is_word(text, t, "from")


def import_bindings(text: String, lines: List[LogicalLine], module: String, is_package: Bool) -> List[ImportBinding]:
    """The bindings of every import statement of the file whose logical
    lines are `lines`, in order, for the file of the dotted `module`
    (`is_package` for an `__init__.mojo`)."""
    var parts = module.split(".")
    var package = List[String]()
    var keep = len(parts) if is_package else len(parts) - 1
    for k in range(keep):
        package.append(String(parts[k]))
    var out = List[ImportBinding]()
    for l in range(len(lines)):
        ref line = lines[l]
        if is_word(text, line.tokens[0], "from"):
            _from(text, line, l, package, out)
        elif is_word(text, line.tokens[0], "import"):
            _import(text, line, l, out)
    return out^
