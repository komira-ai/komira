# =============================================================================
# test_no_symbol_for_local_variable_outside_scope.mojo -- a local is a local
#   symbol of its block, never a global, and is seen nowhere else.
# =============================================================================
#
#   locals_are_never_global  the variables, parameters and nested functions
#       of a body have only `local` ids; no global id holds their names.
#   local_scope_is_its_block  a local's enclosing range is the block it is
#       declared in, exactly: a `var` in an `if` ends with the `if` body, a
#       `for` target with the loop, a parameter with the function.
#   same_name_two_scopes  the same name in two functions, and in two sibling
#       blocks of one function, is a different local each time.
#   assignment_to_a_local_declares_nothing  assigning again to a parameter,
#       a `var`, a loop target or an implicitly declared name, and to an
#       attribute or an element, adds no symbol; a module-level or struct
#       body assignment declares nothing at all.
# =============================================================================

from std.collections import Dict
from std.testing import TestSuite, assert_equal, assert_true

from kg_scip import ScipDocument
from scip_mojo import index_mojo_source

comptime _SRC = """def f(n: Int) -> Int:
    var total = 0
    if n > 0:
        var inside = n
        total = inside
    for i in range(n):
        total += i
    return total


def g() -> Int:
    var total = 2
    return total
"""


def _doc(text: String) raises -> ScipDocument:
    return index_mojo_source("s.mojo", "s", text).document.copy()


def _ranges(doc: ScipDocument) -> Dict[String, List[Int32]]:
    var out = Dict[String, List[Int32]]()
    for i in range(len(doc.occurrences)):
        out[doc.occurrences[i].symbol] = doc.occurrences[i].enclosing_range.copy()
    return out^


def test_locals_are_never_global() raises:
    var doc = _doc(_SRC)
    var local_names: List[String] = ["n", "total", "inside", "i"]
    var wanted: List[String] = ["local f$n", "local f$total", "local f$inside", "local f$i", "local g$total"]
    var globals = 0
    for i in range(len(doc.symbols)):
        ref s = doc.symbols[i]
        if s.symbol.startswith("local "):
            continue
        globals += 1
        for k in range(len(local_names)):
            assert_true(not s.symbol.endswith("/" + local_names[k] + "."), s.symbol + " is a global for a local")
    assert_equal(globals, 2)
    var r = _ranges(doc)
    for k in range(len(wanted)):
        assert_true(wanted[k] in r, "no " + wanted[k])


def test_local_scope_is_its_block() raises:
    var r = _ranges(_doc(_SRC))
    # The function: `def` on line 0 to `return total` on line 7.
    assert_equal(r["local f$n"], [Int32(0), 0, 7, 16])
    assert_equal(r["local f$total"], [Int32(0), 0, 7, 16])
    # The `if` block: line 2 to `total = inside` on line 4, not past it.
    assert_equal(r["local f$inside"], [Int32(2), 4, 4, 22])
    # The loop: line 5 to `total += i` on line 6.
    assert_equal(r["local f$i"], [Int32(5), 4, 6, 18])
    assert_equal(r["local g$total"], [Int32(10), 0, 12, 16])


def test_same_name_two_scopes() raises:
    var text = String(
        "def h(flag: Bool):\n"
        + "    if flag:\n"
        + "        var v = 1\n"
        + "    else:\n"
        + "        var v = 2\n"
        + "    def inner(v: Int):\n"
        + "        pass\n"
    )
    var r = _ranges(_doc(text))
    assert_equal(r["local h$v"], [Int32(1), 4, 2, 17])
    assert_equal(r["local h$v+1"], [Int32(3), 4, 4, 17])
    assert_equal(r["local h$inner$v"], [Int32(5), 4, 6, 12])
    assert_equal(r["local h$inner"], [Int32(5), 4, 6, 12])
    assert_equal(len(r), 6)


def test_assignment_to_a_local_declares_nothing() raises:
    var text = String(
        "comptime X = 1\n"
        + "y = 2\n"
        + "struct S:\n"
        + "    var a: Int\n"
        + "    z = 3\n"
        + "\n"
        + "def k(p: Int, mut q: List[Int]):\n"
        + "    var w = p\n"
        + "    w = 2\n"
        + "    p = 3\n"
        + "    fresh = 4\n"
        + "    fresh = 5\n"
        + "    q[0] = 1\n"
        + "    q.x = 1\n"
        + "    k.attr = 2\n"
        + "    for j in range(2):\n"
        + "        j = 0\n"
        + "    a, b = 1, 2\n"
    )
    var doc = _doc(text)
    var names = List[String]()
    for i in range(len(doc.occurrences)):
        names.append(doc.occurrences[i].symbol)
    assert_equal(
        names,
        [
            String("scip-mojo . . . s/X."),
            "scip-mojo . . . s/S#",
            "scip-mojo . . . s/S#a.",
            "scip-mojo . . . s/k().",
            "local k$p",
            "local k$q",
            "local k$w",
            "local k$fresh",
            "local k$j",
            "local k$a",
            "local k$b",
        ],
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
