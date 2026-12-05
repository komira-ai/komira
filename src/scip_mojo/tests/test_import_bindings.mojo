# =============================================================================
# test_import_bindings.mojo -- what each import form binds, and the type a
#   definition's own line declares.
# =============================================================================
#
#   every_import_form_binds_its_names  `import a.b`, `import a.b as m`,
#       `from m import x, y as z`, a parenthesised list, a star, and the
#       relative forms (`.`, `..`, `...`, `.w`) from a module and from a
#       package's `__init__`: each binding's local name, absolute module,
#       member and token, exactly.
#   malformed_imports_bind_what_precedes_the_defect  a statement that stops
#       being an import (a number, a missing `import`, a dangling `as`, an
#       operator) binds the names before the defect and nothing after it; a
#       relative import above the top package names no module.
#   declared_type_reads_annotations_constructors_and_aliases  `x: T` before
#       the end, `=`, `,`, `)` or `]`; `x = T(...)`, `x = T[...](...)`,
#       `x = T` ending the line; and nothing for anything else.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from scip_mojo.imports import ImportBinding, import_bindings, is_import
from scip_mojo.lexer import logical_lines
from scip_mojo.workspace import declared_type


def _rows(text: String, module: String, is_package: Bool) -> List[String]:
    """`local module member line token` per binding."""
    var lines = logical_lines(text)
    var bindings = import_bindings(text, lines, module, is_package)
    var out = List[String]()
    for b in range(len(bindings)):
        ref x = bindings[b]
        out.append(x.local + " " + x.module + " " + x.member + " " + String(x.line) + " " + String(x.token))
    return out^


def test_every_import_form_binds_its_names() raises:
    var text = String(
        "import a.b.c\n"
        + "import a.b as m, c\n"
        + "from a.b import x, y as z\n"
        + "from a import (p,\n    q,)\n"
        + "from a import *\n"
        + "from . import s\n"
        + "from .. import t\n"
        + "from .w import r\n"
        + "from ...u import v\n"
        + "x = 1\n"
    )
    var rows = _rows(text, "pkg.sub.mod", False)
    assert_equal(
        rows,
        [
            "a a  0 -1",
            "m a.b  1 -1",
            "c c  1 -1",
            "x a.b x 2 5",
            "z a.b y 2 7",
            "p a p 3 4",
            "q a q 3 6",
            " a * 4 -1",
            "s pkg.sub s 5 3",
            "t pkg t 6 4",
            "r pkg.sub.w r 7 4",
            # Three dots climb above `pkg`.
            "v  v 8 4",
        ],
    )
    # In a package's `__init__`, `.` is the package itself.
    assert_equal(_rows("from .x import y\nfrom .. import t\n", "pkg", True), ["y pkg.x y 0 4", "t  t 1 4"])
    var lines = logical_lines(text)
    assert_true(is_import(text, lines[0]))
    assert_true(is_import(text, lines[2]))
    assert_false(is_import(text, lines[9]))


def test_malformed_imports_bind_what_precedes_the_defect() raises:
    var text = String(
        "import 1\n"
        + "import a.\n"
        + "import a as\n"
        + "import b as 1\n"
        + "from a import x as 1\n"
        + "from a import y, 2, w\n"
        + "from import x\n"
        + "from a b\n"
        + "from a\n"
        + "from\n"
        + "from * import x\n"
    )
    assert_equal(
        _rows(text, "pkg.mod", False),
        [
            "a a  1 -1",
            "a a  2 -1",
            "b b  3 -1",
            "x a x 4 3",
            "y a y 5 3",
        ],
    )


def _type(text: String, at: Int) -> String:
    var lines = logical_lines(text)
    var names = declared_type(text, lines[0].tokens, at)
    var out = String()
    for k in range(len(names)):
        if k > 0:
            out += "."
        out += names[k]
    return out^


def test_declared_type_reads_annotations_constructors_and_aliases() raises:
    # `x: T` then the end, `=`, `,`, `)` or `]`.
    assert_equal(_type("var x: Foo", 1), "Foo")
    assert_equal(_type("var x: a.b.Foo[T]", 1), "a.b.Foo")
    assert_equal(_type("var x: Foo = 1", 1), "Foo")
    assert_equal(_type("def f(x: Foo, y: Bar)", 3), "Foo")
    assert_equal(_type("def f(x: Foo, y: Bar)", 7), "Bar")
    assert_equal(_type("struct S[T: Foo]", 3), "Foo")
    assert_equal(_type("var x: Foo + 1", 1), "")
    assert_equal(_type("var x: a.", 1), "")
    assert_equal(_type("var x:", 1), "")
    # `x = T(...)`, `x = T[...](...)`, `x = T` ending the line.
    assert_equal(_type("var x = Foo(1)", 1), "Foo")
    assert_equal(_type("var x = m.Foo[T](1)", 1), "m.Foo")
    assert_equal(_type("comptime A = Foo", 1), "Foo")
    assert_equal(_type("var x = Foo(1).bar", 1), "")
    assert_equal(_type("var x = 1 + 2", 1), "")
    # Nothing after the name, or neither `:` nor `=`.
    assert_equal(_type("var x", 1), "")
    assert_equal(_type("var x, y = 1, 2", 1), "")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
