# The deriver over BUCK, RULES and .bzl files: a target per rule call, the
# links of a load to the .bzl definitions, the same graph from a RULES file
# as from a BUCK file, the kg_code golden left as it is, a file with a
# syntax error indexed in part, and each Starlark input the deriver
# refuses, with its whole message.
from std.testing import assert_equal, assert_false, assert_true

from kg_code import (
    CodeGraph,
    CodeGraphBuilder,
    EDGE_CALLS,
    EDGE_DECLARES,
    EDGE_GOVERNS,
    EDGE_LOADS,
    EDGE_SRCS,
    EDGE_TESTS,
    NODE_TARGET,
    StarlarkSyntaxError,
)

# A build file: three rule calls with a name (one through a load alias),
# one call with none, label `srcs` that are no paths, and a load of a symbol
# the .bzl file does not define.
comptime _BUCK = (
    'load("//tools:defs.bzl", "mojo_library", test = "mojo_test", "missing")\n'
    "\n"
    "mojo_library(\n"
    '    name = "lib",\n'
    '    srcs = ["lib/__init__.mojo", ":generated", "//other:label"] + glob(["x/*.mojo"]),\n'
    '    test_srcs = ["tests/test_a.mojo"],\n'
    ")\n"
    'test(name = "lib_test", srcs = ["tests/test_b.mojo"])\n'
    'filegroup(name = "files", srcs = ["data/a.txt"])\n'
    "package(inherit = True)\n"
)

# The .bzl file it loads: a macro, a private function, and a rule.
comptime _DEFS = (
    "def mojo_library(name, srcs = [], **kwargs):\n"
    '    """Defines a Mojo library."""\n'
    "    _check(name)\n"
    "\n"
    "def _check(name):\n"
    "    pass\n"
    "\n"
    "def _impl(ctx):\n"
    "    return []\n"
    "\n"
    'mojo_test = rule(impl = _impl, doc = "Runs a Mojo test.")\n'
)

# The graph of the two, written by hand from the module header of
# deriver.mojo.
comptime _BOTH = (
    "N\tc//p/BUCK\tfile\tBUCK\tp/BUCK\t0\t\n"
    "N\tc//p/data/a.txt\tfile\ta.txt\tp/data/a.txt\t0\t\n"
    "N\tc//p/lib/__init__.mojo\tfile\t__init__.mojo\tp/lib/__init__.mojo\t0\t\n"
    "N\tc//p/tests/test_a.mojo\tfile\ttest_a.mojo\tp/tests/test_a.mojo\t0\t\n"
    "N\tc//p/tests/test_b.mojo\tfile\ttest_b.mojo\tp/tests/test_b.mojo\t0\t\n"
    "N\tc//p:files\ttarget\tfiles\tp\t9\tfilegroup files\n"
    "N\tc//p:lib\ttarget\tlib\tp\t3\tmojo_library lib\n"
    "N\tc//p:lib_test\ttarget\tlib_test\tp\t8\ttest lib_test\n"
    "N\tc//tools/defs.bzl\tfile\tdefs.bzl\ttools/defs.bzl\t0\t\n"
    "N\tc//tools/defs.bzl%_check\tfunction\t_check\ttools/defs.bzl\t5\tdef _check(name)\n"
    "N\tc//tools/defs.bzl%_impl\tfunction\t_impl\ttools/defs.bzl\t8\tdef _impl(ctx)\n"
    "N\tc//tools/defs.bzl%mojo_library\tmacro\tmojo_library\ttools/defs.bzl\t1\t"
    "def mojo_library(name, srcs, **kwargs)\\nDefines a Mojo library.\n"
    "N\tc//tools/defs.bzl%mojo_test\trule\tmojo_test\ttools/defs.bzl\t11\trule mojo_test\\nRuns a Mojo test.\n"
    "E\tc//p/BUCK\tdeclares\tc//p:files\n"
    "E\tc//p/BUCK\tdeclares\tc//p:lib\n"
    "E\tc//p/BUCK\tdeclares\tc//p:lib_test\n"
    "E\tc//p/BUCK\tloads\tc//tools/defs.bzl\n"
    "E\tc//p/BUCK\tloads\tc//tools/defs.bzl%mojo_library\n"
    "E\tc//p/BUCK\tloads\tc//tools/defs.bzl%mojo_test\n"
    "E\tc//p:files\tsrcs\tc//p/data/a.txt\n"
    "E\tc//p:lib\tcalls\tc//tools/defs.bzl%mojo_library\n"
    "E\tc//p:lib\tsrcs\tc//p/lib/__init__.mojo\n"
    "E\tc//p:lib\ttests\tc//p/tests/test_a.mojo\n"
    "E\tc//p:lib_test\tcalls\tc//tools/defs.bzl%mojo_test\n"
    "E\tc//p:lib_test\tsrcs\tc//p/tests/test_b.mojo\n"
    "E\tc//tools/defs.bzl\tdeclares\tc//tools/defs.bzl%_check\n"
    "E\tc//tools/defs.bzl\tdeclares\tc//tools/defs.bzl%_impl\n"
    "E\tc//tools/defs.bzl\tdeclares\tc//tools/defs.bzl%mojo_library\n"
    "E\tc//tools/defs.bzl\tdeclares\tc//tools/defs.bzl%mojo_test\n"
)

comptime _P = "komira//src/kg_code/tests/fixtures/repo/"
comptime _DIR = "src/kg_code/tests/fixtures/"


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _graph(build_file: String) raises -> CodeGraph:
    """The graph of `_BUCK` as the build file `build_file` and `_DEFS`."""
    var b = CodeGraphBuilder()
    assert_equal(len(b.add_starlark(build_file, _BUCK)), 0)
    assert_equal(len(b.add_starlark("c//tools/defs.bzl", _DEFS)), 0)
    return b.build()


def _error_of(b: CodeGraphBuilder) -> String:
    try:
        _ = b.build()
    except e:
        return String(e)
    return String("<no error>")


def test_buck_target_symbol_per_rule_call() raises:
    # The build file alone: a target node per call with a name, declared by
    # the file, with its srcs and test_srcs paths; no calls edge, as no
    # definition is in the graph.
    var b = CodeGraphBuilder()
    _ = b.add_starlark("c//p/BUCK", _BUCK)
    var g = b.build()
    var declared = g.targets_of("c//p/BUCK", EDGE_DECLARES)
    assert_equal(len(declared), 3)
    assert_equal(declared[0], "c//p:files")
    assert_equal(declared[1], "c//p:lib")
    assert_equal(declared[2], "c//p:lib_test")
    ref lib = g.nodes[g.node_index("c//p:lib")]
    assert_equal(lib.kind, NODE_TARGET)
    assert_equal(lib.label, "lib")
    assert_equal(lib.path, "p")
    assert_equal(lib.line, 3)
    assert_equal(lib.text, "mojo_library lib")
    var srcs = g.targets_of("c//p:lib", EDGE_SRCS)
    assert_equal(len(srcs), 1)
    assert_equal(srcs[0], "c//p/lib/__init__.mojo")
    assert_true(g.has_edge("c//p:lib", EDGE_TESTS, "c//p/tests/test_a.mojo"))
    assert_equal(len(g.sources_of(EDGE_CALLS, "c//tools/defs.bzl%mojo_library")), 0)
    # The loaded .bzl file is a node; its symbols, which the graph does not
    # hold, are not.
    assert_true(g.has_edge("c//p/BUCK", EDGE_LOADS, "c//tools/defs.bzl"))
    assert_equal(g.node_index("c//tools/defs.bzl%mojo_library"), -1)
    # A build file at the root of its cell: the package is `c//`.
    var r = CodeGraphBuilder()
    _ = r.add_starlark("c//BUCK", 'cc(name = "root", srcs = ["a.c"])\n')
    var rg = r.build()
    assert_equal(
        rg.dump(),
        "N\tc//:root\ttarget\troot\t\t1\tcc root\n"
        "N\tc//BUCK\tfile\tBUCK\tBUCK\t0\t\n"
        "N\tc//a.c\tfile\ta.c\ta.c\t0\t\n"
        "E\tc//:root\tsrcs\tc//a.c\n"
        "E\tc//BUCK\tdeclares\tc//:root\n",
    )


def test_load_statement_links_to_bzl_definition() raises:
    # The load links the build file to each definition it loads (by its
    # name in the .bzl file, also when bound to another name here), and a
    # target to the macro or rule it calls. A symbol the .bzl file does not
    # define, and a call of a rule no load binds (filegroup), link nothing.
    assert_equal(_graph("c//p/BUCK").dump(), _BOTH)


def test_rules_file_same_as_buck_file_for_same_content() raises:
    var buck = _graph("c//p/BUCK").dump()
    var rules = _graph("c//p/RULES").dump()
    assert_true(buck != rules)
    assert_equal(buck.replace("BUCK", "RULES"), rules)


def test_input_order_and_repeats_do_not_change_the_graph() raises:
    var b = CodeGraphBuilder()
    for _ in range(2):
        _ = b.add_starlark("c//tools/defs.bzl", _DEFS)
        _ = b.add_starlark("c//p/BUCK", _BUCK)
    assert_equal(b.build().dump(), _BOTH)


def _fixture(with_buck: Bool) raises -> CodeGraph:
    """The graph of kg_code's fixture repo from the golden's inputs, and
    with `with_buck` its BUCK file too."""
    var b = CodeGraphBuilder()
    b.add_uquery_json(_read(String(_DIR) + "kgfix_uquery.json"))
    b.add_mojo_doc_json(String("komira//src/kg_code/tests/fixtures/repo:kgfix"), _read("kgfix_doc.json"))
    var srcs: List[String] = [
        "kgfix/__init__.mojo",
        "kgfix/shapes.mojo",
        "kgfix/sub/__init__.mojo",
        "kgfix/sub/leaf.mojo",
        "tests/test_dot.mojo",
        "tests/test_grid.mojo",
    ]
    for i in range(len(srcs)):
        b.add_source(String(_P) + srcs[i], _read(String(_DIR) + "repo/" + srcs[i]))
    var doc_path = String(_DIR) + "repo/docs/kgfix.md"
    b.add_markdown(doc_path, _read(doc_path))
    if with_buck:
        var errors = b.add_starlark(String(_P) + "BUCK", _read(String(_DIR) + "repo/BUCK"))
        assert_equal(len(errors), 0)
    return b.build()


def test_kg_code_golden_unchanged() raises:
    var golden = _read(String(_DIR) + "kgfix_graph.golden")
    # The golden's inputs give the golden, byte for byte.
    assert_equal(_fixture(False).dump(), golden)
    # The fixture's BUCK file only adds to it: every node and edge of the
    # golden is still there, the same, and the BUCK file declares the
    # targets the uquery output gave (left as it gave them) and the two it
    # skipped.
    var g = _fixture(True)
    var got = "\n" + g.dump()
    var lines = golden.split("\n")
    for i in range(len(lines)):
        if lines[i].byte_length() > 0:
            assert_true(got.find("\n" + lines[i] + "\n").or_else(-1) >= 0, "the golden line is gone: " + lines[i])
    var declared = g.targets_of(String(_P) + "BUCK", EDGE_DECLARES)
    assert_equal(len(declared), 4)
    assert_equal(declared[0], "komira//src/kg_code/tests/fixtures/repo:files")
    assert_equal(declared[1], "komira//src/kg_code/tests/fixtures/repo:kgfix")
    assert_equal(declared[2], "komira//src/kg_code/tests/fixtures/repo:kgfix_doc")
    assert_equal(declared[3], "komira//src/kg_code/tests/fixtures/repo:kgfix_dot_test")
    assert_true(g.has_edge(String(_P) + "BUCK", EDGE_LOADS, "komira//tools/build/mojo/defs.bzl"))
    assert_true(g.has_edge(String(_P) + "BUCK", EDGE_LOADS, "komira//tools/build/mojo/doc.bzl"))


def test_syntax_error_file_yields_partial_index_with_error_count() raises:
    var b = CodeGraphBuilder()
    var errors = b.add_starlark(
        "c//p/BUCK",
        'cc(name = "a", srcs = ["a.c"])\ncc(name = "b" srcs = ["b.c"])\ncc(name = "c", srcs = ["c.c"])\n',
    )
    assert_equal(len(errors), 1)
    var e: StarlarkSyntaxError = errors[0].copy()
    assert_equal(e.line, 2)
    assert_equal(e.column, 15)
    assert_equal(e.message, "expected `)`, found `srcs`")
    var g = b.build()
    var declared = g.targets_of("c//p/BUCK", EDGE_DECLARES)
    assert_equal(len(declared), 2)
    assert_equal(declared[0], "c//p:a")
    assert_equal(declared[1], "c//p:c")
    assert_true(g.has_edge("c//p:c", EDGE_SRCS, "c//p/c.c"))
    assert_equal(g.node_index("c//p:b"), -1)
    assert_equal(g.node_index("c//p/b.c"), -1)


def test_a_target_the_uquery_output_has_is_left_as_it_is() raises:
    # c//p:lib is a library of the uquery output, c//p:dep a label it names
    # in deps only. The build file defines both: the nodes keep what the
    # uquery output gave, and the edges are added.
    var b = CodeGraphBuilder()
    b.add_uquery_json('{"c//p:lib": {"buck.type": "mojo_library_rule", "deps": ["c//p:dep"], "srcs": ["c//p/lib/__init__.mojo"]}}')
    _ = b.add_starlark("c//p/BUCK", 'my_lib(name = "lib", srcs = ["lib/__init__.mojo", "lib/a.mojo"])\ncc(name = "dep")\n')
    var g = b.build()
    ref lib = g.nodes[g.node_index("c//p:lib")]
    assert_equal(lib.text, "mojo_library lib")
    assert_equal(lib.line, 0)
    ref dep = g.nodes[g.node_index("c//p:dep")]
    assert_equal(dep.text, "")
    assert_equal(dep.line, 0)
    assert_true(g.has_edge("c//p/BUCK", EDGE_DECLARES, "c//p:lib"))
    assert_true(g.has_edge("c//p/BUCK", EDGE_DECLARES, "c//p:dep"))
    assert_true(g.has_edge("c//p:lib", EDGE_SRCS, "c//p/lib/__init__.mojo"))
    assert_true(g.has_edge("c//p:lib", EDGE_SRCS, "c//p/lib/a.mojo"))


def test_load_labels_name_bzl_files() raises:
    var b = CodeGraphBuilder()
    _ = b.add_starlark(
        "c//a/b/BUCK",
        'load("@other//x:y.bzl", "s1")\n'
        'load("other//x:z.bzl", "s2")\n'
        'load("//x:w.bzl", "s3")\n'
        'load(":v.bzl", "s4")\n'
        'load("u.bzl", "s5")\n'
        'load("//:t.bzl", "s6")\n',
    )
    _ = b.add_starlark("c//BUCK", 'load(":r.bzl", "s7")\nload("q.bzl", "s8")\n')
    var g = b.build()
    var a = g.targets_of("c//a/b/BUCK", EDGE_LOADS)
    assert_equal(len(a), 6)
    assert_equal(a[0], "c//a/b/u.bzl")
    assert_equal(a[1], "c//a/b/v.bzl")
    assert_equal(a[2], "c//t.bzl")
    assert_equal(a[3], "c//x/w.bzl")
    assert_equal(a[4], "other//x/y.bzl")
    assert_equal(a[5], "other//x/z.bzl")
    var root = g.targets_of("c//BUCK", EDGE_LOADS)
    assert_equal(len(root), 2)
    assert_equal(root[0], "c//q.bzl")
    assert_equal(root[1], "c//r.bzl")


def test_a_private_symbol_is_not_loaded_and_an_empty_src_is_no_path() raises:
    var b = CodeGraphBuilder()
    _ = b.add_starlark(
        "c//p/BUCK",
        'load("//t:d.bzl", "_helper", "pub")\n_helper(name = "a", srcs = [""])\npub(name = "b")\n',
    )
    _ = b.add_starlark("c//t/d.bzl", "def _helper(name):\n    pass\n\ndef pub(name):\n    pass\n")
    var g = b.build()
    var loads = g.targets_of("c//p/BUCK", EDGE_LOADS)
    assert_equal(len(loads), 2)
    assert_equal(loads[0], "c//t/d.bzl")
    assert_equal(loads[1], "c//t/d.bzl%pub")
    assert_equal(len(g.targets_of("c//p:a", EDGE_CALLS)), 0)
    assert_equal(len(g.targets_of("c//p:a", EDGE_SRCS)), 0)
    assert_true(g.has_edge("c//p:b", EDGE_CALLS, "c//t/d.bzl%pub"))


def test_a_def_in_a_build_file_and_a_target_in_a_bzl_file_give_nothing() raises:
    var b = CodeGraphBuilder()
    _ = b.add_starlark("c//p/BUCK", "def f():\n    pass\nr = rule(impl = f)\n")
    _ = b.add_starlark("c//p/defs.bzl", 'cc(name = "x", srcs = ["x.c"])\n')
    assert_equal(
        b.build().dump(),
        "N\tc//p/BUCK\tfile\tBUCK\tp/BUCK\t0\t\nN\tc//p/defs.bzl\tfile\tdefs.bzl\tp/defs.bzl\t0\t\n",
    )


def test_a_document_governs_a_target_only_a_build_file_defines() raises:
    var b = CodeGraphBuilder()
    _ = b.add_starlark("c//p/BUCK", 'filegroup(name = "files")\n')
    b.add_markdown("docs/p.md", "---\ngoverns: [//p:files]\n---\n")
    assert_true(b.build().has_edge("docs/p.md", EDGE_GOVERNS, "c//p:files"))


def test_starlark_inputs_the_deriver_refuses() raises:
    var twice = CodeGraphBuilder()
    _ = twice.add_starlark("c//p/BUCK", 'cc(name = "a")\n')
    _ = twice.add_starlark("c//p/BUCK", 'cc(name = "b")\n')
    assert_equal(_error_of(twice), "kg_code: Starlark file c//p/BUCK is added twice with different text")

    var no_cell = CodeGraphBuilder()
    _ = no_cell.add_starlark("p/BUCK", 'cc(name = "a")\n')
    assert_equal(_error_of(no_cell), "kg_code: Starlark file p/BUCK is not a label `cell//path`")

    var other_name = CodeGraphBuilder()
    _ = other_name.add_starlark("c//p/BUILD", 'cc(name = "a")\n')
    assert_equal(_error_of(other_name), "kg_code: Starlark file c//p/BUILD is not a BUCK, RULES or .bzl file")

    var both = CodeGraphBuilder()
    _ = both.add_starlark("c//p/BUCK", 'cc(name = "a")\n')
    _ = both.add_starlark("c//p/RULES", 'cc(name = "a")\n')
    assert_equal(_error_of(both), "kg_code: c//p:a is defined twice, in c//p/BUCK and in c//p/RULES")

    var one_file = CodeGraphBuilder()
    _ = one_file.add_starlark("c//p/BUCK", 'cc(name = "a")\ngenrule(name = "a")\n')
    assert_equal(_error_of(one_file), "kg_code: c//p:a is defined twice, in c//p/BUCK and in c//p/BUCK")

    var symbol = CodeGraphBuilder()
    _ = symbol.add_starlark("c//p/defs.bzl", "def f():\n    pass\n\nf = rule(impl = g)\n")
    assert_equal(_error_of(symbol), "kg_code: c//p/defs.bzl%f is defined twice, in c//p/defs.bzl and in c//p/defs.bzl")

    # A uquery `srcs` entry shaped like a label is a file node with the id
    # the build file's target would have.
    var clash = CodeGraphBuilder()
    clash.add_uquery_json('{"c//p:lib": {"buck.type": "mojo_library_rule", "srcs": ["c//p:a"]}}')
    _ = clash.add_starlark("c//p/BUCK", 'cc(name = "a")\n')
    assert_equal(_error_of(clash), "kg_code: two nodes have the id c//p:a: a file and a target")


def main() raises:
    test_buck_target_symbol_per_rule_call()
    test_load_statement_links_to_bzl_definition()
    test_rules_file_same_as_buck_file_for_same_content()
    test_input_order_and_repeats_do_not_change_the_graph()
    test_kg_code_golden_unchanged()
    test_syntax_error_file_yields_partial_index_with_error_count()
    test_a_target_the_uquery_output_has_is_left_as_it_is()
    test_load_labels_name_bzl_files()
    test_a_private_symbol_is_not_loaded_and_an_empty_src_is_no_path()
    test_a_def_in_a_build_file_and_a_target_in_a_bzl_file_give_nothing()
    test_a_document_governs_a_target_only_a_build_file_defines()
    test_starlark_inputs_the_deriver_refuses()
    print("OK")
