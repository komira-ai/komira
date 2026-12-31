# =============================================================================
# test_reference_edges.mojo -- each way a use resolves, or does not.
# =============================================================================
#
# A library `app` (a package `__init__`, `other`, `starred`, `sub/__init__`,
# `m`, `scopes` and `tail`) and the outcome of each use: the symbols it
# references, `possible`, or the reason it is unresolved.
#
#   attributes_follow_modules_types_and_written_types  a module's member,
#       a submodule, a type's member, an overload set, a value whose type a
#       constructor or an annotation writes, an alias of a type, re-exports
#       through star imports, and an alias cycle, which ends; a member a
#       module lacks is missing, one a type lacks is possible, and so is an
#       attribute of a call, a parenthesis, a string or a value of no
#       written type; what comes from a package outside the closure is
#       external, and so are its attributes.
#   import_lines_reference_with_the_import_role  each imported name is a
#       use with the import role: resolved, missing (a module the closure
#       lacks, a relative import above the top) or external.
#   words_that_name_nothing_are_not_uses  keywords, `_`, decorator names,
#       keyword argument names, conventions before a name or `[`, an
#       unclosed backtick name; a convention word used as a variable is a
#       use.
#   bare_names_resolve_to_the_innermost_declaration  a local visible at the
#       use and declared before it, a nested function's parameter over the
#       outer local, a nested function, `comptime` or struct anywhere in its
#       owner, `Self` in a struct, a local struct or not in one, `self` of a
#       struct method, a trait method, a nested function and a plain
#       function, a one-line function's parameter, a local after its block
#       ends, and an overloaded function.
#   the_workspace_refuses_what_it_cannot_place  a library added twice, an
#       import name or path that is not names, a source of no library or
#       added twice, an unknown library or file, a dep never added, and a
#       closure with two libraries of one import name.
#   closures_follow_deps_transitively  a dep of a dep is in the closure,
#       once, and a library outside it is not; a workspace changed after it
#       indexed indexes again with the change.
#   definitions_alone_count_no_uses  index_mojo_source writes no use.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_raises, assert_true

from kg_scip import SCIP_ROLE_DEFINITION, SCIP_ROLE_IMPORT
from scip_mojo import MojoIndex, MojoUse, MojoWorkspace, index_mojo_source, index_references

comptime _APP = "scip-mojo . . . app/"
comptime _OTHER = "scip-mojo . . . app/other/"

comptime _INIT = "from .other import Point\n"

comptime _OTHER_TEXT = (
    "struct Point:\n"
    + "    var x: Int\n"
    + "    comptime ORIGIN = 0\n"
    + "\n"
    + "    def norm(self) -> Int:\n"
    + "        return self.x\n"
    + "\n"
    + "    def norm(self, scale: Int) -> Int:\n"
    + "        return self.x * scale\n"
    + "\n"
    + "    @staticmethod\n"
    + "    def make() -> Point:\n"
    + "        return Point()\n"
    + "\n"
    + "trait Shape:\n"
    + "    def area(self) -> Int:\n"
    + "        return self.sides()\n"
    + "\n"
    + "def make_point() -> Point:\n"
    + "    return Point()\n"
    + "\n"
    + "def make_point(x: Int) -> Point:\n"
    + "    return Point()\n"
    + "\n"
    + "comptime P = Point\n"
    + "comptime A = B\n"
    + "comptime B = A\n"
)

comptime _M = (
    "import app.other  # L0\n"
    + "import app.other as o\n"
    + "from app import other  # L2\n"
    + "from app.nothing import thing  # L3\n"
    + "from ...toohigh import far  # L4\n"
    + "from app.starred import *\n"
    + "from app import *\n"
    + "import std.os\n"
    + "from std.collections import Dict  # L8\n"
    + "\n"
    + "@always_inline\n"
    + "@app.deco\n"
    + '@parameter("x")\n'
    + "@\n"
    + "@1\n"
    + "def use(out self_: Int, ref [origin] w: Int, flag: Bool):  # L15\n"
    + "    var q = o.Point()  # L16\n"
    + "    var t: o.Point = o.Point.make()  # L17\n"
    + "    out = q.norm() + q.x.bit_length() + o.nothing + o.Point.missing  # L18\n"
    + "    app.other.make_point(key=1, _ = 2).norm()  # L19\n"
    + "    other.make_point() + t.norm  # L20\n"
    + "    _ = o.P.make() + o.A.x + Point + missing_star + thing + far + starred + o.Shape.area  # L21\n"
    + '    std.os.getenv("a").strip() + Dict.new() + (q).x + "s".join()  # L22\n'
    + "    var v = `unclosed\n"
    + "    return out  # L24\n"
)

comptime _SCOPES = (
    "comptime LIMIT = 3\n"
    + "\n"
    + "struct Box:\n"
    + "    var size: Int\n"
    + "\n"
    + "    def grow(mut self, by: Int) -> Self:  # G5\n"
    + "        var size = self.size + by  # G6\n"
    + "        def inner(self) -> Int:\n"
    + "            return self.size  # G8\n"
    + "        return Self()  # G9\n"
    + "\n"
    + "trait Counted:\n"
    + "    def count(self) -> Int:\n"
    + "        return self.count()  # G13\n"
    + "\n"
    + "def free(self) -> Int:\n"
    + "    return self.size  # G16\n"
    + "\n"
    + "def f(x: Int) -> Int:\n"
    + "    var y = x + LIMIT  # G19\n"
    + "    def inner(x: Int) -> Int:\n"
    + "        return x + y  # G21\n"
    + "    comptime W = 4\n"
    + "    struct Local:\n"
    + "        def m(self) -> Self:  # G24\n"
    + "            return Self()\n"
    + "    trait LocalT:\n"
    + "        pass\n"
    + "    if x:\n"
    + "        var z = 1\n"
    + "    return inner(y) + W + z + Self + k(1)  # G30\n"
    + "\n"
    + "def k(a: Int) -> Int: return a  # G32\n"
    + "def k(a: Int, b: Int) -> Int: return a\n"
)


def _app() raises -> MojoWorkspace:
    var ws = MojoWorkspace()
    ws.add_library("//app", "app", List[String]())
    ws.add_source("//app", "__init__.mojo", _INIT, "app/__init__.mojo")
    ws.add_source("//app", "other.mojo", _OTHER_TEXT, "app/other.mojo")
    ws.add_source("//app", "starred.mojo", "from app.other import *\n", "app/starred.mojo")
    ws.add_source("//app", "sub/__init__.mojo", "from .. import other\n", "app/sub/__init__.mojo")
    ws.add_source("//app", "m.mojo", _M, "app/m.mojo")
    ws.add_source("//app", "scopes.mojo", _SCOPES, "app/scopes.mojo")
    ws.add_source("//app", "tail.mojo", "def g(x: Int):\n    g(x", "app/tail.mojo")
    return ws^


def _is_name_byte(c: UInt8) -> Bool:
    var i = Int(c)
    return (i >= 0x30 and i <= 0x39) or (i >= 0x41 and i <= 0x5A) or (i >= 0x61 and i <= 0x7A) or i == 0x5F


def _line(text: String, tag: String) raises -> Int:
    """The 0-based line that ends with the comment `# <tag>`."""
    var lines = text.split("\n")
    for i in range(len(lines)):
        if lines[i].endswith("# " + tag):
            return i
    raise Error("no line " + tag)


def _col(text: String, line: Int, word: String, nth: Int) raises -> Int:
    """The column of the `nth` whole-word `word` on `line`."""
    var lines = text.split("\n")
    var s = String(lines[line])
    var b = s.as_bytes()
    var seen = 0
    var from_ = 0
    while True:
        var at = s.find(word, from_).or_else(-1)
        if at < 0:
            raise Error("no " + word + " on line " + String(line))
        from_ = at + 1
        var end = at + word.byte_length()
        var whole = (at == 0 or not _is_name_byte(b[at - 1])) and (end >= len(b) or not _is_name_byte(b[end]))
        if whole:
            if seen == nth:
                return at
            seen += 1


def _outcome(ix: MojoIndex, text: String, tag: String, word: String, nth: Int = 0) raises -> String:
    """What the use of `word` on the line tagged `tag` is: the symbols it
    references (`|`-joined), `possible`, the unresolved reason, or `-`."""
    var line = _line(text, tag)
    var col = _col(text, line, word, nth)
    var out = String()
    for o in range(len(ix.document.occurrences)):
        ref occ = ix.document.occurrences[o]
        if occ.symbol_roles & SCIP_ROLE_DEFINITION == 0 and Int(occ.range[0]) == line and Int(occ.range[1]) == col:
            if out.byte_length() > 0:
                out += "|"
            out += occ.symbol
    if out.byte_length() > 0:
        return out^
    for u in range(len(ix.possible)):
        if Int(ix.possible[u].range[0]) == line and Int(ix.possible[u].range[1]) == col:
            return "possible"
    for u in range(len(ix.unresolved)):
        if Int(ix.unresolved[u].range[0]) == line and Int(ix.unresolved[u].range[1]) == col:
            return ix.unresolved[u].reason
    return "-"


def test_attributes_follow_modules_types_and_written_types() raises:
    var ws = _app()
    var ix = index_references(ws, "//app", "m.mojo")
    var point = _OTHER + "Point#"
    # A module alias, its member, and a type's static member.
    assert_equal(_outcome(ix, _M, "L16", "o"), _OTHER)
    assert_equal(_outcome(ix, _M, "L16", "Point"), point)
    assert_equal(_outcome(ix, _M, "L17", "Point", 1), point)
    assert_equal(_outcome(ix, _M, "L17", "make"), point + "make().")
    # `var q = o.Point()` writes q's type; an overload set is every overload.
    assert_equal(_outcome(ix, _M, "L18", "q"), "local use$q")
    assert_equal(_outcome(ix, _M, "L18", "norm"), point + "norm().|" + point + "norm(+1).")
    assert_equal(_outcome(ix, _M, "L18", "x"), point + "x.")
    # `x: Int` writes a type the closure does not hold.
    assert_equal(_outcome(ix, _M, "L18", "bit_length"), "possible")
    assert_equal(_outcome(ix, _M, "L18", "nothing"), "missing")
    assert_equal(_outcome(ix, _M, "L18", "missing"), "possible")
    # `import app.other` binds `app`; `other` is a submodule.
    assert_equal(_outcome(ix, _M, "L19", "app"), _APP)
    assert_equal(_outcome(ix, _M, "L19", "other"), _OTHER)
    assert_equal(_outcome(ix, _M, "L19", "make_point"), _OTHER + "make_point().|" + _OTHER + "make_point(+1).")
    assert_equal(_outcome(ix, _M, "L19", "norm"), "possible")
    assert_equal(_outcome(ix, _M, "L20", "other"), _OTHER)
    # `t: o.Point` writes t's type.
    assert_equal(_outcome(ix, _M, "L20", "norm"), point + "norm().|" + point + "norm(+1).")
    # An alias of a type, a cycle of aliases, star re-exports.
    assert_equal(_outcome(ix, _M, "L21", "P"), _OTHER + "P.")
    assert_equal(_outcome(ix, _M, "L21", "make"), point + "make().")
    assert_equal(_outcome(ix, _M, "L21", "A"), _OTHER + "A.")
    assert_equal(_outcome(ix, _M, "L21", "x"), "possible")
    assert_equal(_outcome(ix, _M, "L21", "Point"), point)
    assert_equal(_outcome(ix, _M, "L21", "missing_star"), "unbound")
    assert_equal(_outcome(ix, _M, "L21", "thing"), "missing")
    assert_equal(_outcome(ix, _M, "L21", "far"), "missing")
    assert_equal(_outcome(ix, _M, "L21", "starred"), "scip-mojo . . . app/starred/")
    assert_equal(_outcome(ix, _M, "L21", "area"), _OTHER + "Shape#area().")
    # Outside the closure, and what is not a name's attribute.
    assert_equal(_outcome(ix, _M, "L22", "std"), "external")
    assert_equal(_outcome(ix, _M, "L22", "os"), "external")
    assert_equal(_outcome(ix, _M, "L22", "getenv"), "external")
    assert_equal(_outcome(ix, _M, "L22", "strip"), "possible")
    assert_equal(_outcome(ix, _M, "L22", "Dict"), "external")
    assert_equal(_outcome(ix, _M, "L22", "new"), "external")
    assert_equal(_outcome(ix, _M, "L22", "q"), "local use$q")
    assert_equal(_outcome(ix, _M, "L22", "x"), "possible")
    assert_equal(_outcome(ix, _M, "L22", "join"), "possible")
    # The trait's own `self` is of the trait, which declares no `sides`.
    var other = index_references(ws, "//app", "other.mojo")
    assert_equal(other.possible[len(other.possible) - 1].name, "sides")
    # `from .. import other` in app/sub/__init__.mojo.
    var sub = index_references(ws, "//app", "sub/__init__.mojo")
    assert_equal(sub.resolved, 1)
    assert_equal(sub.document.occurrences[len(sub.document.occurrences) - 1].symbol, _OTHER)


def test_import_lines_reference_with_the_import_role() raises:
    var ws = _app()
    var ix = index_references(ws, "//app", "m.mojo")
    assert_equal(_outcome(ix, _M, "L2", "other"), _OTHER)
    assert_equal(_outcome(ix, _M, "L3", "thing"), "missing")
    assert_equal(_outcome(ix, _M, "L4", "far"), "missing")
    assert_equal(_outcome(ix, _M, "L8", "Dict"), "external")
    # `import a.b`, `import a as m` and a star bind no member to reference.
    assert_equal(_outcome(ix, _M, "L0", "app"), "-")
    assert_equal(_outcome(ix, _M, "L0", "other"), "-")
    var roles = -1
    for o in range(len(ix.document.occurrences)):
        ref occ = ix.document.occurrences[o]
        if Int(occ.range[0]) == 2 and occ.symbol_roles & SCIP_ROLE_DEFINITION == 0:
            roles = Int(occ.symbol_roles)
    assert_equal(roles, Int(SCIP_ROLE_IMPORT))
    var external = 0
    for u in range(len(ix.unresolved)):
        if ix.unresolved[u].range[0] == 8:
            assert_equal(ix.unresolved[u].name, "Dict")
            external += 1
    assert_equal(external, 1)


def test_words_that_name_nothing_are_not_uses() raises:
    var ws = _app()
    var ix = index_references(ws, "//app", "m.mojo")
    # Keywords, conventions before a name or `[`, definitions.
    assert_equal(_outcome(ix, _M, "L15", "def"), "-")
    assert_equal(_outcome(ix, _M, "L15", "use"), "-")
    assert_equal(_outcome(ix, _M, "L15", "out"), "-")
    assert_equal(_outcome(ix, _M, "L15", "ref"), "-")
    assert_equal(_outcome(ix, _M, "L15", "origin"), "unbound")
    assert_equal(_outcome(ix, _M, "L15", "Bool"), "unbound")
    # A keyword argument's name and `_`.
    assert_equal(_outcome(ix, _M, "L19", "key"), "-")
    assert_equal(_outcome(ix, _M, "L19", "_"), "-")
    assert_equal(_outcome(ix, _M, "L21", "_"), "-")
    # `out` as a variable: assigned (its definition), then read last on its
    # line.
    assert_equal(_outcome(ix, _M, "L18", "out"), "-")
    assert_equal(_outcome(ix, _M, "L24", "out"), "local use$out")
    # No use on the decorator lines; the unclosed backtick name names nothing.
    for u in range(len(ix.unresolved)):
        assert_true(ix.unresolved[u].range[0] < 10 or ix.unresolved[u].range[0] > 14, ix.unresolved[u].name)
        assert_true(ix.unresolved[u].range[0] != 23, ix.unresolved[u].name)
    for o in range(len(ix.document.occurrences)):
        ref occ = ix.document.occurrences[o]
        if occ.symbol_roles & SCIP_ROLE_DEFINITION == 0:
            assert_true(occ.range[0] < 10 or occ.range[0] > 14, occ.symbol)


def test_bare_names_resolve_to_the_innermost_declaration() raises:
    var ws = _app()
    var ix = index_references(ws, "//app", "scopes.mojo")
    comptime S = "scip-mojo . . . app/scopes/"
    assert_equal(_outcome(ix, _SCOPES, "G5", "Self"), S + "Box#")
    assert_equal(_outcome(ix, _SCOPES, "G6", "self"), "local Box$grow$self")
    assert_equal(_outcome(ix, _SCOPES, "G6", "size", 1), S + "Box#size.")
    assert_equal(_outcome(ix, _SCOPES, "G6", "by"), "local Box$grow$by")
    # The `self` of a function nested in a method is of no written type.
    assert_equal(_outcome(ix, _SCOPES, "G8", "self"), "local Box$grow$inner$self")
    assert_equal(_outcome(ix, _SCOPES, "G8", "size"), "possible")
    assert_equal(_outcome(ix, _SCOPES, "G9", "Self"), S + "Box#")
    assert_equal(_outcome(ix, _SCOPES, "G13", "count"), S + "Counted#count().")
    assert_equal(_outcome(ix, _SCOPES, "G16", "self"), "local free$self")
    assert_equal(_outcome(ix, _SCOPES, "G16", "size"), "possible")
    assert_equal(_outcome(ix, _SCOPES, "G19", "x"), "local f$x")
    assert_equal(_outcome(ix, _SCOPES, "G19", "LIMIT"), S + "LIMIT.")
    assert_equal(_outcome(ix, _SCOPES, "G21", "x"), "local f$inner$x")
    assert_equal(_outcome(ix, _SCOPES, "G21", "y"), "local f$y")
    assert_equal(_outcome(ix, _SCOPES, "G24", "Self"), "local f$Local")
    assert_equal(_outcome(ix, _SCOPES, "G30", "inner"), "local f$inner")
    assert_equal(_outcome(ix, _SCOPES, "G30", "y"), "local f$y")
    assert_equal(_outcome(ix, _SCOPES, "G30", "W"), "local f$W")
    assert_equal(_outcome(ix, _SCOPES, "G30", "z"), "unbound")
    assert_equal(_outcome(ix, _SCOPES, "G30", "Self"), "unbound")
    assert_equal(_outcome(ix, _SCOPES, "G30", "k"), S + "k().|" + S + "k(+1).")
    assert_equal(_outcome(ix, _SCOPES, "G32", "a", 1), "local k$a")
    # An unclosed bracket runs to the end of the text; the name last in it
    # is a use.
    var tail = index_references(ws, "//app", "tail.mojo")
    assert_equal(tail.document.occurrences[len(tail.document.occurrences) - 1].symbol, "local g$x")


def test_the_workspace_refuses_what_it_cannot_place() raises:
    var ws = MojoWorkspace()
    ws.add_library("//app", "app", List[String]())
    with assert_raises(contains="scip_mojo: library `//app` is added twice"):
        ws.add_library("//app", "other", List[String]())
    with assert_raises(contains="scip_mojo: library `//x`: import name `a-b` is not a name of ASCII letters"):
        ws.add_library("//x", "a-b", List[String]())
    with assert_raises(contains="scip_mojo: source `m.mojo` of library `//nope`, which was not added"):
        ws.add_source("//nope", "m.mojo", "", "m.mojo")
    with assert_raises(contains="scip_mojo: library `//app`: `m.txt` is not a relative `.mojo` path"):
        ws.add_source("//app", "m.txt", "", "m.txt")
    with assert_raises(contains="scip_mojo: library `//app`: `/m.mojo` is not a relative `.mojo` path"):
        ws.add_source("//app", "/m.mojo", "", "/m.mojo")
    with assert_raises(contains="scip_mojo: library `//app`: `a-b/m.mojo` is not a path of names"):
        ws.add_source("//app", "a-b/m.mojo", "", "a-b/m.mojo")
    ws.add_source("//app", "m.mojo", "", "m.mojo")
    with assert_raises(contains="scip_mojo: library `//app`: source `m.mojo` is added twice"):
        ws.add_source("//app", "m.mojo", "", "m.mojo")
    with assert_raises(contains="scip_mojo: library `//nope` was not added"):
        _ = index_references(ws, "//nope", "m.mojo")
    with assert_raises(contains="scip_mojo: library `//app` has no source `x.mojo`"):
        _ = index_references(ws, "//app", "x.mojo")
    ws.add_library("//bad", "bad", ["//ghost"])
    with assert_raises(contains="scip_mojo: library `//bad` depends on `//ghost`, which was not added"):
        _ = index_references(ws, "//app", "m.mojo")
    var dup = MojoWorkspace()
    dup.add_library("//a1", "same", List[String]())
    dup.add_library("//a2", "same", List[String]())
    dup.add_library("//top", "top", ["//a1", "//a2"])
    dup.add_source("//top", "m.mojo", "", "m.mojo")
    with assert_raises(contains="scip_mojo: the deps closure of `//top` holds two libraries imported as `same`: `//a1` and `//a2`"):
        _ = index_references(dup, "//top", "m.mojo")


def test_closures_follow_deps_transitively() raises:
    var ws = MojoWorkspace()
    ws.add_library("//c", "c", List[String]())
    ws.add_library("//b", "b", ["//c"])
    ws.add_library("//app", "app", ["//b", "//c"])
    ws.add_library("//far", "far", List[String]())
    ws.add_source("//c", "__init__.mojo", "def deep():\n    pass\n", "c/__init__.mojo")
    ws.add_source("//far", "__init__.mojo", "def away():\n    pass\n", "far/__init__.mojo")
    var text = String("from c import deep\nfrom far import away\n")
    ws.add_source("//app", "m.mojo", text, "app/m.mojo")
    var first = index_references(ws, "//app", "m.mojo")
    assert_equal(first.resolved, 1)
    assert_equal(first.unresolved[0].name, "away")
    assert_equal(first.unresolved[0].reason, "external")
    # Indexed again, sealed: the same.
    var again = index_references(ws, "//app", "m.mojo")
    assert_equal(again.resolved, 1)
    # A dep added after: `far` is reached once app lists it.
    ws.add_library("//app2", "app2", ["//b", "//far"])
    ws.add_source("//app2", "m.mojo", text, "app2/m.mojo")
    var later = index_references(ws, "//app2", "m.mojo")
    assert_equal(later.resolved, 2)
    assert_equal(len(later.unresolved), 0)


def test_definitions_alone_count_no_uses() raises:
    var ix = index_mojo_source("m.mojo", "m", "def f(x: Int):\n    g(x)\n")
    assert_equal(ix.resolved, 0)
    assert_equal(len(ix.possible), 0)
    assert_equal(len(ix.unresolved), 0)
    var use = MojoUse([Int32(0), 1, 2], "g", "unbound")
    assert_equal(use.name, "g")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
