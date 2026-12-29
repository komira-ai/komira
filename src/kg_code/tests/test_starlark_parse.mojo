# The Starlark parser: what it keeps of each top-level statement, every form
# of the grammar a BUCK, RULES or .bzl file may hold (parsed with no error
# and nothing kept), each syntax error's message and position, and how a
# file goes on after an error. What a file declares is compared whole, as
# text.
from std.testing import assert_equal

from kg_code.starlark_parse import StarlarkFile, parse_starlark


def _join(items: List[String]) -> String:
    var out = String("[")
    for i in range(len(items)):
        out += (", " if i > 0 else "") + items[i]
    return out + "]"


def _show(text: String) -> String:
    """What `text` declares, one line per item, in this order: loads,
    targets, defs, rules, errors."""
    var f = parse_starlark(text)
    var out = String("")
    for i in range(len(f.loads)):
        ref l = f.loads[i]
        out += "load " + l.module + " " + _join(l.symbols) + " as " + _join(l.locals) + " @" + String(l.line) + "\n"
    for i in range(len(f.targets)):
        ref t = f.targets[i]
        out += "target " + t.rule + " " + t.name + " @" + String(t.line)
        out += " srcs=" + _join(t.srcs) + " test_srcs=" + _join(t.test_srcs) + "\n"
    for i in range(len(f.defs)):
        ref d = f.defs[i]
        out += "def " + d.name + " @" + String(d.line) + " " + d.signature + " | " + d.summary + "\n"
    for i in range(len(f.rules)):
        ref r = f.rules[i]
        out += "rule " + r.name + " @" + String(r.line) + " | " + r.doc + "\n"
    for i in range(len(f.errors)):
        ref e = f.errors[i]
        out += "error " + String(e.line) + ":" + String(e.column) + " " + e.message + "\n"
    return out^


def _error(text: String) -> String:
    """The first syntax error of `text`, as `line:column message`."""
    var f = parse_starlark(text)
    if len(f.errors) == 0:
        return String("<no error>")
    ref e = f.errors[0]
    return String(e.line) + ":" + String(e.column) + " " + e.message


def test_a_build_file_gives_loads_and_targets() raises:
    var src = String(
        'load("@komira//tools/build/mojo:defs.bzl", "mojo_library", test = "mojo_test",)\n'
        "\n"
        "# A target.\n"
        "mojo_library(\n"
        '    name = "lib",\n'
        '    srcs = ["lib/__init__.mojo", "lib/a.mojo"] + glob(["lib/gen/*.mojo"]),\n'
        '    test_srcs = ["tests/test_a.mojo"],\n'
        '    deps = ["//src/json:json"],\n'
        ")\n"
        'test(name = "lib_test", srcs = glob(["x"]) + [":gen", "t.mojo", 1])\n'
        'filegroup(name = "files", srcs = native_glob())\n'
    )
    assert_equal(
        _show(src),
        "load @komira//tools/build/mojo:defs.bzl [mojo_library, mojo_test] as [mojo_library, test] @1\n"
        "target mojo_library lib @4 srcs=[lib/__init__.mojo, lib/a.mojo] test_srcs=[tests/test_a.mojo]\n"
        "target test lib_test @10 srcs=[:gen, t.mojo] test_srcs=[]\n"
        "target filegroup files @11 srcs=[] test_srcs=[]\n",
    )


def test_calls_that_are_no_target() raises:
    # No `name`, a name that is no string, a function that is no plain name,
    # a call in an expression, and calls inside a block.
    var src = String(
        'package(inherit = True)\n'
        "mojo_library(name = NAME)\n"
        'native.genrule(name = "g")\n'
        'x = mojo_library(name = "assigned")\n'
        '[mojo_test(name = n) for n in ["a", "b"]]\n'
        "if True:\n"
        '    mojo_library(name = "in_if")\n'
        "for n in []:\n"
        '    mojo_library(name = "in_for")\n'
        "f(*args, **kwargs)\n"
        "f()(name = 'called_result')\n"
    )
    assert_equal(_show(src), "")


def test_a_bzl_file_gives_defs_and_rules() raises:
    var src = String(
        'load(":providers.bzl", "MojoInfo")\n'
        "\n"
        "def mojo_library(name, srcs = [], *args, deps: list[str] = [], **kwargs) -> None:\n"
        '    """\n'
        "    Defines a Mojo library.\n"
        "\n"
        "    More text.\n"
        '    """\n'
        "    _helper(name)\n"
        "\n"
        "def _helper(name, *, flag = False):\n"
        "    def inner(x):\n"
        "        return x\n"
        "    return inner\n"
        "\n"
        "def one_line(): pass\n"
        "\n"
        "def no_doc(a):\n"
        "    x = 'not a docstring' + a\n"
        "\n"
        "def blank_doc():\n"
        '    """   """\n'
        "\n"
        "def _impl(ctx):\n"
        "    return []\n"
        "\n"
        "my_rule = rule(impl = _impl, attrs = {}, doc = 'Builds a thing.')\n"
        "bare_rule = rule(impl = _impl)\n"
        "typed_rule: Rule = rule(impl = _impl)\n"
        "not_a_rule = provider(fields = ['a'])\n"
        "x += rule(impl = _impl)\n"
        "a.b = rule(impl = _impl)\n"
    )
    assert_equal(
        _show(src),
        "load :providers.bzl [MojoInfo] as [MojoInfo] @1\n"
        "def mojo_library @3 def mojo_library(name, srcs, *args, deps, **kwargs) | Defines a Mojo library.\n"
        "def _helper @11 def _helper(name, *, flag) | \n"
        "def one_line @16 def one_line() | \n"
        "def no_doc @18 def no_doc(a) | \n"
        "def blank_doc @21 def blank_doc() | \n"
        "def _impl @24 def _impl(ctx) | \n"
        "rule my_rule @27 | Builds a thing.\n"
        "rule bare_rule @28 | \n"
        "rule typed_rule @29 | \n",
    )


def test_every_form_of_the_grammar_parses() raises:
    # Each statement and expression form once; nothing here is kept but
    # the def, and no error is raised.
    var src = String(
        "def every_form(a, b = 1, *c, d: int = 2, **e):\n"
        "    x = lambda: 0\n"
        "    y = lambda p, q = 1: (p, q)\n"
        "    z = a if b else c\n"
        "    w = a or b and not c == d != e < f > g <= h >= i in j not in k\n"
        "    v = a | b ^ c & d << e >> f + g - h * i / j // k % l\n"
        "    u = -a + +b - ~c\n"
        "    t = a.b.c(d)[e][f:g][:][::h][i:][::][:j:]\n"
        "    s = (), (a), (a, b), (a,), [], [a, b,], {}, {a: b, c: d,}\n"
        "    r = [x for x in a if x for y, z, in b], {k: v for k, v in c.items() if v}\n"
        "    q = f(a, *b, k = c, **d,)\n"
        "    x += 1; y -= 1;\n"
        "    if a:\n"
        "        pass\n"
        "    elif b:\n"
        "        break\n"
        "    elif c: continue\n"
        "    else:\n"
        "        return\n"
        "    for (i, j) in pairs:\n"
        "        return i, j\n"
        "    return not a\n"
        "    return lambda: 1\n"
        "    return -a\n"
        "    return 'a' + \"b\" + 1.5 + 0x10\n"
        "    return a,\n"
        "    for x in 1, 2:\n"
        "        pass\n"
        "    return (1, )\n"
    )
    assert_equal(_show(src), "def every_form @1 def every_form(a, b, *c, d, **e) | \n")


def test_a_load_or_target_inside_a_block_is_not_kept() raises:
    var src = String(
        "if True:\n"
        '    load(":a.bzl", "a")\n'
        "def f():\n"
        '    load(":b.bzl", "b")\n'
    )
    assert_equal(_show(src), "def f @3 def f() | \n")


def test_syntax_errors_name_what_was_expected_and_what_was_found() raises:
    # Found: a name or an operator (quoted), a number, a string, the end of
    # a line, an indented line, the end of a block, the end of the file, and
    # what the lexer stopped at.
    assert_equal(_error("load(1)\n"), "1:6 expected the module to load, a string, found a number")
    assert_equal(_error('def "f"(): pass\n'), "1:5 expected the name of the function, found a string")
    assert_equal(_error("x = \n"), "1:5 expected an expression, found the end of the line")
    assert_equal(_error("  x = 1\n"), "1:3 expected an expression, found an indented line")
    assert_equal(_error("if a:\n    def f():\nx = 1\n"), "3:1 expected an indented line, found the end of a block")
    assert_equal(_error("def f():\n"), "2:1 expected an indented line, found the end of the file")
    assert_equal(_error("x = $\n"), "1:5 unexpected character `$`")
    assert_equal(_error("x = y z\n"), "1:7 expected the end of the line, found `z`")
    # A bracket open at the end of the text: the line ends at the end of
    # the text, after its last line break.
    assert_equal(_error("x = (1\n"), "2:1 expected `)`, found the end of the line")
    # Each other thing the parser expects.
    assert_equal(_error("def if(): pass\n"), "1:5 expected the name of the function, found `if`")
    assert_equal(_error("def f(1): pass\n"), "1:7 expected a parameter name, found a number")
    assert_equal(_error("def f() pass\n"), "1:9 expected `:`, found `pass`")
    assert_equal(_error("x = a.if\n"), "1:7 expected an attribute name, found `if`")
    assert_equal(_error("x = a if b\n"), "1:11 expected `else`, found the end of the line")
    assert_equal(_error("for x y: pass\n"), "1:7 expected `in`, found `y`")
    assert_equal(_error("return and\n"), "1:8 expected the end of the line, found `and`")
    assert_equal(_error("x = a not b\n"), "1:7 expected the end of the line, found `not`")
    assert_equal(_error("x = )\n"), "1:5 expected an expression, found `)`")
    assert_equal(_error("x = [1 2]\n"), "1:8 expected `]`, found a number")
    assert_equal(_error("x = {1 2}\n"), "1:8 expected `:`, found a number")
    assert_equal(_error("x = a[1 2]\n"), "1:9 expected `]`, found a number")
    assert_equal(_error("f(a b)\n"), "1:5 expected `)`, found `b`")
    assert_equal(_error('load(":a.bzl", b)\n'), "1:16 expected a symbol to load, a string, found `b`")
    assert_equal(_error('load(":a.bzl" "b")\n'), "1:15 expected `)`, found a string")
    assert_equal(_error("load x\n"), "1:6 expected `(`, found `x`")
    # A load of no symbol is refused at the `load`.
    assert_equal(_error('x = 1\n  \nload(":a.bzl",)\n'), "3:1 load of :a.bzl loads no symbol")


def test_after_an_error_the_next_statement_is_read() raises:
    # The middle target is broken; the ones before and after it are kept.
    var src = String(
        'cc(name = "a")\n'
        'cc(name = "b" srcs = [])\n'
        'cc(name = "c")\n'
    )
    assert_equal(
        _show(src),
        "target cc a @1 srcs=[] test_srcs=[]\n"
        "target cc c @3 srcs=[] test_srcs=[]\n"
        "error 2:15 expected `)`, found `srcs`\n",
    )


def test_an_unclosed_bracket_ends_at_the_next_statement() raises:
    # The lexer reads the lines after an open bracket into it; reading goes
    # on at the next line, after the statement's first, that starts with a
    # name in column 0 (an indented line or a blank one is not one).
    var src = String(
        'cc(name = "a",\n'
        '   srcs = ["x"]\n'
        "\n"
        'cc(name = "b")\n'
        'cc(name = "c")\n'
    )
    assert_equal(
        _show(src),
        "target cc b @4 srcs=[] test_srcs=[]\n"
        "target cc c @5 srcs=[] test_srcs=[]\n"
        "error 4:1 expected `)`, found `cc`\n",
    )


def test_an_error_goes_on_at_the_next_statement_not_in_a_string() raises:
    # The column-0 line inside the triple-quoted string is no statement;
    # the next one is found by the lexer, outside the string.
    var src = String(
        'genrule(name = "x", cmd = """\n'
        "echo hi\n"
        '""", srcs = [] ] )\n'
        'cc(name = "y")\n'
    )
    assert_equal(
        _show(src),
        "target cc y @4 srcs=[] test_srcs=[]\nerror 3:16 expected `)`, found `]`\n",
    )


def test_an_error_in_an_if_goes_on_after_its_else() raises:
    var src = String(
        "if a:\n"
        "    x = )\n"
        "else:\n"
        "    pass\n"
        'cc(name = "z")\n'
    )
    assert_equal(
        _show(src),
        "target cc z @5 srcs=[] test_srcs=[]\nerror 2:9 expected an expression, found `)`\n",
    )


def test_an_error_in_a_def_drops_the_def_only() raises:
    var src = String(
        "def broken(a):\n"
        '    """Doc."""\n'
        "    x = (a\n"
        "    return x\n"
        "\n"
        "def kept():\n"
        "    pass\n"
    )
    assert_equal(
        _show(src),
        "def kept @6 def kept() | \nerror 4:5 expected `)`, found `return`\n",
    )


def test_a_statement_before_the_error_on_its_line_is_kept() raises:
    assert_equal(
        _show('cc(name = "a"); cc(name = )\n'),
        "target cc a @1 srcs=[] test_srcs=[]\nerror 1:27 expected an expression, found `)`\n",
    )


def test_errors_on_the_last_line_and_from_the_lexer() raises:
    # An unclosed string is a lexer error; the statement after its line is
    # read. An error on the last line leaves nothing to read after it.
    var src = String(
        "x = 'open\n"
        'cc(name = "a")\n'
        "y = (\n"
    )
    assert_equal(
        _show(src),
        "target cc a @2 srcs=[] test_srcs=[]\n"
        "error 1:5 the string is not closed\n"
        "error 4:1 expected an expression, found the end of the line\n",
    )


def main() raises:
    test_a_build_file_gives_loads_and_targets()
    test_calls_that_are_no_target()
    test_a_bzl_file_gives_defs_and_rules()
    test_every_form_of_the_grammar_parses()
    test_a_load_or_target_inside_a_block_is_not_kept()
    test_syntax_errors_name_what_was_expected_and_what_was_found()
    test_after_an_error_the_next_statement_is_read()
    test_an_unclosed_bracket_ends_at_the_next_statement()
    test_an_error_goes_on_at_the_next_statement_not_in_a_string()
    test_an_error_in_an_if_goes_on_after_its_else()
    test_an_error_in_a_def_drops_the_def_only()
    test_a_statement_before_the_error_on_its_line_is_kept()
    test_errors_on_the_last_line_and_from_the_lexer()
    print("OK")
