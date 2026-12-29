# =============================================================================
# test_symbol_ids_stable_when_body_changes.mojo -- a symbol id names a
#   declaration, not where it is or what its body holds.
# =============================================================================
#
#   ids_survive_body_edits  rewriting function and method bodies (other
#       statements, more lines, new locals, a new docstring) keeps every
#       global id and every parameter's id; only positions move.
#   ids_survive_new_declarations  adding a function above the others, and a
#       method above another, changes no other id.
#   overload_ids_follow_file_order  the n-th overload of a name is
#       `(+n)` whatever the bodies hold; a body edit to the first keeps both.
#   positions_follow_the_text  the ranges do move with the text: a
#       declaration pushed down three lines is three lines lower, and its
#       enclosing range ends at its body's new last line.
# =============================================================================

from std.collections import Dict
from std.testing import TestSuite, assert_equal, assert_true

from kg_scip import ScipDocument
from scip_mojo import index_mojo_source

comptime _BEFORE = """struct Point(Copyable, Movable):
    var x: Int

    def norm(self, scale: Int) -> Int:
        return self.x * scale


def area(width: Int, height: Int) -> Int:
    return width * height


def pick(x: Int) -> Int:
    return x


def pick(x: String) -> String:
    return x
"""

comptime _AFTER = """struct Point(Copyable, Movable):
    var x: Int

    def norm(self, scale: Int) -> Int:
        \"\"\"Now documented.\"\"\"
        var squared = self.x * self.x
        if squared > 0:
            return squared * scale
        return 0


def area(width: Int, height: Int) -> Int:
    var product = width * height
    var unused = 0
    for i in range(3):
        unused += i
    return product


def pick(x: Int) -> Int:
    var y = x + 1
    return y - 1


def pick(x: String) -> String:
    return x
"""

comptime _GROWN = """def first_added(z: Int) -> Int:
    return z


struct Point(Copyable, Movable):
    var x: Int

    def added_method(self) -> Int:
        return 0

    def norm(self, scale: Int) -> Int:
        return self.x * scale


def area(width: Int, height: Int) -> Int:
    return width * height


def pick(x: Int) -> Int:
    return x


def pick(x: String) -> String:
    return x
"""


def _ids(text: String) raises -> Dict[String, Int]:
    """The ids of every symbol, each to the line its definition is on."""
    var doc = index_mojo_source("m.mojo", "m", text).document.copy()
    var out = Dict[String, Int]()
    for i in range(len(doc.occurrences)):
        out[doc.occurrences[i].symbol] = Int(doc.occurrences[i].range[0])
    return out^


def _wanted() -> List[String]:
    return [
        "local Point$norm$scale",
        "local Point$norm$self",
        "local area$height",
        "local area$width",
        "local pick$x",
        "local pick+1$x",
        "scip-mojo . . . m/Point#",
        "scip-mojo . . . m/Point#norm().",
        "scip-mojo . . . m/Point#x.",
        "scip-mojo . . . m/area().",
        "scip-mojo . . . m/pick().",
        "scip-mojo . . . m/pick(+1).",
    ]


def test_ids_survive_body_edits() raises:
    var before = _ids(_BEFORE)
    var after = _ids(_AFTER)
    var wanted = _wanted()
    assert_equal(len(before), len(wanted))
    for i in range(len(wanted)):
        assert_true(wanted[i] in before, "before: no " + wanted[i])
        assert_true(wanted[i] in after, "after the body edits: no " + wanted[i])
    # The edits add locals and nothing else.
    var added = List[String]()
    for e in after.items():
        if e.key not in before:
            added.append(e.key)
    assert_equal(len(added), 5)
    for i in range(len(added)):
        assert_true(added[i].startswith("local "), "a body edit added the global " + added[i])


def test_ids_survive_new_declarations() raises:
    var before = _ids(_BEFORE)
    var grown = _ids(_GROWN)
    for e in before.items():
        assert_true(e.key in grown, "adding declarations lost " + e.key)
    assert_true("scip-mojo . . . m/first_added()." in grown)
    assert_true("scip-mojo . . . m/Point#added_method()." in grown)


def test_overload_ids_follow_file_order() raises:
    var after = _ids(_AFTER)
    assert_equal(after["scip-mojo . . . m/pick()."], 19)
    assert_equal(after["scip-mojo . . . m/pick(+1)."], 24)
    assert_equal(after["local pick+1$x"], 24)


def test_positions_follow_the_text() raises:
    var before = _ids(_BEFORE)
    var grown = _ids(_GROWN)
    assert_equal(before["scip-mojo . . . m/area()."], 7)
    assert_equal(grown["scip-mojo . . . m/area()."], 14)
    var doc = index_mojo_source("m.mojo", "m", _AFTER).document.copy()
    for i in range(len(doc.occurrences)):
        ref o = doc.occurrences[i]
        if o.symbol == "scip-mojo . . . m/Point#norm().":
            # From `def` (line 3, column 4) to the end of `return 0` (line 8).
            assert_equal(o.enclosing_range, [Int32(3), 4, 8, 16])
        if o.symbol == "scip-mojo . . . m/area().":
            assert_equal(o.enclosing_range, [Int32(11), 0, 16, 18])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
