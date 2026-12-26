# =============================================================================
# test_references_resolve_through_imports.mojo -- uses resolved by import path
#   and the deps closure, never by a name alone.
# =============================================================================
#
#   import_alias_resolves  a name imported under an alias (`from m import X
#       as Y`, `import a.b as m`) references the definition in the module the
#       import names, and the import's own name is a reference with the
#       import role.
#   same_name_in_two_packages_not_confused  two libraries define `Config`
#       and two structs define `run`: each use references the one its import
#       or its receiver's type names; a library outside the closure is never
#       reached, even when it defines the name.
#   method_on_unknown_receiver_goes_to_possible  an attribute of a value
#       whose type is not written (a parameter with no type, a call's
#       result, a subscript) is a possible reference and no occurrence;
#       the same call on a value of a written type is a reference.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from kg_scip import SCIP_ROLE_DEFINITION, SCIP_ROLE_IMPORT, ScipDocument
from scip_mojo import MojoIndex, MojoWorkspace, index_references


def _at(ix: MojoIndex, text: String, line: Int, word: String, nth: Int = 0) -> List[Int32]:
    """The range of the `nth` occurrence of `word` on 0-based `line`."""
    var lines = text.split("\n")
    var s = String(lines[line])
    var from_ = 0
    var col = -1
    for _ in range(nth + 1):
        col = s.find(word, from_).or_else(-1)
        from_ = col + 1
    return [Int32(line), Int32(col), Int32(col + word.byte_length())]


def _references(doc: ScipDocument, r: List[Int32]) -> List[String]:
    """The symbols the non-definition occurrences at `r` reference."""
    var out = List[String]()
    for o in range(len(doc.occurrences)):
        ref occ = doc.occurrences[o]
        if occ.symbol_roles & SCIP_ROLE_DEFINITION == 0 and occ.range == r:
            out.append(occ.symbol)
    return out^


def _roles(doc: ScipDocument, r: List[Int32]) -> Int32:
    for o in range(len(doc.occurrences)):
        if doc.occurrences[o].range == r and doc.occurrences[o].symbol_roles & SCIP_ROLE_DEFINITION == 0:
            return doc.occurrences[o].symbol_roles
    return -1


def _is_possible(ix: MojoIndex, r: List[Int32]) -> Bool:
    for u in range(len(ix.possible)):
        if ix.possible[u].range == r:
            return True
    return False


def test_import_alias_resolves() raises:
    var ws = MojoWorkspace()
    ws.add_library("//lib:beta", "beta", List[String]())
    ws.add_library("//lib:app", "app", ["//lib:beta"])
    ws.add_source("//lib:beta", "__init__.mojo", "", "beta/__init__.mojo")
    ws.add_source(
        "//lib:beta",
        "config.mojo",
        "struct Config:\n    var size: Int\n\n    def __init__(out self):\n        self.size = 1\n",
        "beta/config.mojo",
    )
    var text = String(
        "from beta.config import Config as Cfg\n"
        + "import beta.config as bc\n"
        + "\n"
        + "def make() -> Cfg:\n"
        + "    var a = Cfg()\n"
        + "    var b = bc.Config()\n"
        + "    return a\n"
    )
    ws.add_source("//lib:app", "main.mojo", text, "app/main.mojo")
    var ix = index_references(ws, "//lib:app", "main.mojo")
    var config = String("scip-mojo . . . beta/config/Config#")
    # The import names the definition, with the import role.
    var imported = _at(ix, text, 0, "Config")
    assert_equal(_references(ix.document, imported), [config])
    assert_equal(_roles(ix.document, imported), SCIP_ROLE_IMPORT)
    # The alias, wherever it is used, is the definition.
    assert_equal(_references(ix.document, _at(ix, text, 3, "Cfg")), [config])
    assert_equal(_references(ix.document, _at(ix, text, 4, "Cfg")), [config])
    assert_equal(_roles(ix.document, _at(ix, text, 4, "Cfg")), 0)
    # A module alias is the module, and its member the definition.
    assert_equal(_references(ix.document, _at(ix, text, 5, "bc")), ["scip-mojo . . . beta/config/"])
    assert_equal(_references(ix.document, _at(ix, text, 5, "Config")), [config])
    # The local `a` is its definition.
    assert_equal(_references(ix.document, _at(ix, text, 6, "a")), ["local make$a"])
    assert_equal(len(ix.unresolved), 0)
    assert_equal(len(ix.possible), 0)
    assert_equal(ix.resolved, 6)


def test_same_name_in_two_packages_not_confused() raises:
    var ws = MojoWorkspace()
    ws.add_library("//lib:alpha", "alpha", List[String]())
    ws.add_library("//lib:beta", "beta", List[String]())
    ws.add_library("//lib:gamma", "gamma", List[String]())
    ws.add_library("//lib:app", "app", ["//lib:alpha", "//lib:beta"])
    ws.add_source("//lib:alpha", "__init__.mojo", "struct Config:\n    pass\n", "alpha/__init__.mojo")
    ws.add_source("//lib:beta", "__init__.mojo", "struct Config:\n    pass\n", "beta/__init__.mojo")
    ws.add_source("//lib:gamma", "__init__.mojo", "def helper():\n    pass\n", "gamma/__init__.mojo")
    var uses_beta = String(
        "from beta import Config\n"
        + "from gamma import helper\n"
        + "\n"
        + "struct A:\n"
        + "    def run(self):\n"
        + "        pass\n"
        + "\n"
        + "    def go(self):\n"
        + "        self.run()\n"
        + "\n"
        + "struct B:\n"
        + "    def run(self):\n"
        + "        pass\n"
        + "\n"
        + "    def go(self):\n"
        + "        self.run()\n"
        + "\n"
        + "def f(c: Config):\n"
        + "    helper()\n"
    )
    ws.add_source("//lib:app", "uses_beta.mojo", uses_beta, "app/uses_beta.mojo")
    ws.add_source("//lib:app", "uses_alpha.mojo", "from alpha import Config\n\ncomptime C = Config\n", "app/uses_alpha.mojo")
    var b = index_references(ws, "//lib:app", "uses_beta.mojo")
    assert_equal(_references(b.document, _at(b, uses_beta, 17, "Config")), ["scip-mojo . . . beta/Config#"])
    assert_equal(_references(b.document, _at(b, uses_beta, 8, "run")), ["scip-mojo . . . app/uses_beta/A#run()."])
    assert_equal(_references(b.document, _at(b, uses_beta, 15, "run")), ["scip-mojo . . . app/uses_beta/B#run()."])
    # gamma defines `helper`, but app does not depend on gamma.
    assert_equal(len(_references(b.document, _at(b, uses_beta, 18, "helper"))), 0)
    assert_equal(len(b.unresolved), 2)
    assert_equal(b.unresolved[0].name, "helper")
    assert_equal(b.unresolved[0].reason, "external")
    assert_equal(b.unresolved[1].reason, "external")
    var a = index_references(ws, "//lib:app", "uses_alpha.mojo")
    assert_equal(
        _references(a.document, _at(a, "from alpha import Config\n\ncomptime C = Config\n", 2, "Config")),
        ["scip-mojo . . . alpha/Config#"],
    )


def test_method_on_unknown_receiver_goes_to_possible() raises:
    var ws = MojoWorkspace()
    ws.add_library("//lib:app", "app", List[String]())
    var text = String(
        "struct Runner:\n"
        + "    def run(self):\n"
        + "        pass\n"
        + "\n"
        + "def make() -> Runner:\n"
        + "    return Runner()\n"
        + "\n"
        + "def f(x, items: List[Runner], typed: Runner):\n"
        + "    x.run()\n"
        + "    make().run()\n"
        + "    items[0].run()\n"
        + "    typed.run()\n"
    )
    ws.add_source("//lib:app", "m.mojo", text, "app/m.mojo")
    var ix = index_references(ws, "//lib:app", "m.mojo")
    for line in range(8, 11):
        var r = _at(ix, text, line, "run")
        assert_true(_is_possible(ix, r), "line " + String(line + 1))
        assert_equal(len(_references(ix.document, r)), 0)
    assert_equal(len(ix.possible), 3)
    assert_equal(ix.possible[0].name, "run")
    assert_equal(ix.possible[0].reason, "")
    assert_equal(_references(ix.document, _at(ix, text, 11, "run")), ["scip-mojo . . . app/m/Runner#run()."])
    assert_false(_is_possible(ix, _at(ix, text, 11, "run")))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
