# kg_code

The code graph deriver: what the build already knows about Mojo code, and
what BUCK, RULES and `.bzl` files declare, as graph nodes and edges.

`CodeGraphBuilder` takes five inputs, in any order, and `build()` returns
a `CodeGraph`:

- `add_uquery_json(text)`: the output of `buck2 uquery <targets> --json
  --output-attribute '^(buck\.type|deps|srcs|test_srcs|import_name)$'`. Each
  `mojo_library_rule`, `mojo_binary_rule` and `mojo_test_rule` is a `target`
  node, each `srcs` and `test_srcs` entry a `file` node, with `deps`, `srcs`
  and `tests` edges. A test target is a `tests` edge from each library it
  depends on, so a library's tests are its welded tests and its standalone
  test targets together.
- `add_mojo_doc_json(label, text)`: a library's `mojo doc` JSON, as the
  [`mojo_doc_json`](https://github.com/komira-ai/komira/blob/main/tools/build/mojo/doc.md) rule makes it. Each
  struct, trait, module-level function, `comptime` and method is a node
  (overloads are one), with `declares` edges from its file (or its struct)
  and `conforms` edges to the traits of the graph it conforms to.
- `add_source(file_id, text)`: a Mojo source the uquery output lists (a
  Starlark target's `srcs` do not count). Its import lines give
  `imports` edges to the libraries it imports, and it gives each
  declaration in it its line (the JSON has none).
- `add_starlark(file_id, text)`: a BUCK, RULES or `.bzl` file
  (`cell//path/to/BUCK`), read by its syntax alone. A RULES file is read
  as a BUCK file: the same text gives the same graph. Each call in a BUCK
  or RULES file with a `name = "..."` is a `target` node (the label
  `<package>:<name>`, its line the call's) the file `declares`, with
  `srcs` and `tests` edges to the paths of its `srcs` and `test_srcs`
  list literals. Each top-level `def` of a `.bzl` file is a `macro` (a
  `function` when its name starts with `_`) and each `<name> = rule(...)`
  a `rule`, with the id `<file>%<name>`. A `load` is a `loads` edge to the
  `.bzl` file and to each symbol it loads that the graph holds (a `_`
  name is private to its file and loads nothing), and a
  target is a `calls` edge to the loaded macro or rule it calls. A target
  the uquery output has already is left as it gave it; the file only adds
  edges. `add_starlark` returns the file's syntax errors (each a
  `StarlarkSyntaxError`: line, column, message): a top-level statement
  with one is left out, and the statements before and after it are read.
- `add_markdown(path, text)`: a document, a `doc` node with `governs`
  edges to the targets and files its front matter lists.

The graph holds each node once and each edge once, nodes sorted by id and
edges by source, kind and destination, so equal inputs give equal bytes.
An input added twice counts once. An input added again with other content
is refused: a document, a source, a Starlark file or a label's doc JSON
with other text (byte for byte), a target with another rule (any `buck.type`, also one
the deriver reads nothing from), `srcs`, `test_srcs`, `deps`
or import name. So is a symbol two libraries declare in two files, and a
target or `.bzl` symbol two Starlark statements define. Every
edge any input gives is kept, so the order of adding never decides.
`dump()` writes it as text, one line per node and edge; `node_batch()` and
`edge_batch()` give it as Arrow record batches (`node_schema()`,
`edge_schema()`). An input the deriver cannot place raises an error that
names it, for example `kg_code: source c//p/z.mojo is in no
target's srcs or test_srcs`.

The line scans are public too: `imported_modules(text)`,
`declaration_line(lines, keyword, name, indent, after)` and
`read_front_matter(path, text)`, which returns a `FrontMatter`.

```mojo module
from kg_code import CodeGraphBuilder, FrontMatter, KgEdge, KgNode
from kg_code import EDGE_CONFORMS, EDGE_DECLARES, EDGE_DEPS, EDGE_GOVERNS
from kg_code import EDGE_IMPORTS, EDGE_SRCS, EDGE_TESTS
from kg_code import NODE_ALIAS, NODE_DOC, NODE_FILE, NODE_FUNCTION
from kg_code import NODE_METHOD, NODE_STRUCT, NODE_TARGET, NODE_TRAIT
from kg_code import declaration_line, imported_modules, read_front_matter
from kg_code import edge_schema, node_schema
from std.testing import assert_equal, assert_true


def main() raises:
    var b = CodeGraphBuilder()
    b.add_uquery_json(
        '{"c//p:app": {"buck.type": "mojo_binary_rule", "deps": ["c//q:lib"], "srcs": ["c//p/main.mojo"]}}'
    )
    b.add_source("c//p/main.mojo", "from lib.util import helper\n")
    b.add_markdown("docs/app.md", "---\ntitle: App\ngoverns: [//p:app]\n---\n")
    var g = b.build()
    assert_true(g.has_edge("c//p/main.mojo", EDGE_IMPORTS, "c//q:lib"))
    assert_true(g.has_edge("c//p:app", EDGE_DEPS, "c//q:lib"))
    assert_true(g.has_edge("c//p:app", EDGE_SRCS, "c//p/main.mojo"))
    assert_equal(g.targets_of("docs/app.md", EDGE_GOVERNS)[0], "c//p:app")
    assert_equal(g.sources_of(EDGE_GOVERNS, "c//p:app")[0], "docs/app.md")
    var node: KgNode = g.nodes[g.node_index("c//p/main.mojo")].copy()
    assert_equal(node.kind, NODE_FILE)
    assert_equal(g.nodes[g.node_index("c//q:lib")].kind, NODE_TARGET)
    assert_equal(g.nodes[g.node_index("docs/app.md")].kind, NODE_DOC)
    var first: KgEdge = g.edges[0].copy()
    assert_equal(first.kind, EDGE_IMPORTS)
    assert_equal(g.node_batch().num_rows(), len(g.nodes))
    assert_equal(g.edge_batch().num_rows(), len(g.edges))
    assert_equal(node_schema().num_columns(), 6)
    assert_equal(edge_schema().num_columns(), 3)
    assert_true(g.dump().startswith("N\tc//p/main.mojo\tfile\tmain.mojo\tp/main.mojo\t0\t\n"))

    # The kinds a library's doc JSON and tests add.
    var kinds = [NODE_STRUCT, NODE_TRAIT, NODE_FUNCTION, NODE_METHOD, NODE_ALIAS]
    assert_equal(len(kinds), 5)
    assert_equal(EDGE_DECLARES + " " + EDGE_CONFORMS + " " + EDGE_TESTS, "declares conforms tests")

    assert_equal(imported_modules("import a.b as c\n")[0], "a.b")
    assert_equal(declaration_line(["def f():", "    pass"], "def", "f", 0, 0), 1)
    var fm: FrontMatter = read_front_matter("d.md", "---\ngoverns: [x]\n---\n")
    assert_equal(fm.governs[0], "x")

    # A library's declarations come from its `mojo doc` JSON.
    var lb = CodeGraphBuilder()
    lb.add_uquery_json('{"c//q:lib": {"buck.type": "mojo_library_rule", "srcs": ["c//q/lib/__init__.mojo"]}}')
    lb.add_mojo_doc_json(
        "c//q:lib",
        '{"decl": {"kind": "package", "name": "lib", "packages": [], "modules": [{"kind": "module", "name": "__init__",'
        + ' "functions": [{"kind": "function", "name": "helper", "overloads": [{"signature": "def helper()", "summary": "Helps."}]}]}]}}',
    )
    var lg = lb.build()
    assert_equal(lg.nodes[lg.node_index("lib.helper")].text, "def helper()\nHelps.")
    assert_true(lg.has_edge("c//q/lib/__init__.mojo", EDGE_DECLARES, "lib.helper"))
```

A BUCK or RULES file and the `.bzl` file it loads:

```mojo module
from kg_code import CodeGraphBuilder, StarlarkSyntaxError
from kg_code import EDGE_CALLS, EDGE_DECLARES, EDGE_LOADS, EDGE_SRCS
from kg_code import NODE_MACRO, NODE_RULE, NODE_TARGET
from std.testing import assert_equal, assert_true


def main() raises:
    var b = CodeGraphBuilder()
    var errors: List[StarlarkSyntaxError] = b.add_starlark(
        "c//p/RULES",
        'load("//tools:defs.bzl", "mojo_library")\n'
        + 'mojo_library(name = "lib", srcs = ["lib/__init__.mojo"])\n',
    )
    assert_equal(len(errors), 0)
    _ = b.add_starlark(
        "c//tools/defs.bzl",
        'def mojo_library(name, srcs = []):\n    """A Mojo library."""\n    pass\n'
        + "mojo_rule = rule(impl = _impl)\n",
    )
    var g = b.build()
    assert_equal(g.nodes[g.node_index("c//p:lib")].kind, NODE_TARGET)
    assert_equal(g.nodes[g.node_index("c//p:lib")].line, 2)
    assert_true(g.has_edge("c//p/RULES", EDGE_DECLARES, "c//p:lib"))
    assert_true(g.has_edge("c//p:lib", EDGE_SRCS, "c//p/lib/__init__.mojo"))
    assert_true(g.has_edge("c//p/RULES", EDGE_LOADS, "c//tools/defs.bzl"))
    assert_true(g.has_edge("c//p/RULES", EDGE_LOADS, "c//tools/defs.bzl%mojo_library"))
    assert_true(g.has_edge("c//p:lib", EDGE_CALLS, "c//tools/defs.bzl%mojo_library"))
    var macro = g.nodes[g.node_index("c//tools/defs.bzl%mojo_library")].copy()
    assert_equal(macro.kind, NODE_MACRO)
    assert_equal(macro.text, "def mojo_library(name, srcs)\nA Mojo library.")
    assert_equal(g.nodes[g.node_index("c//tools/defs.bzl%mojo_rule")].kind, NODE_RULE)
```

A file with a syntax error is read in part:

```mojo module
from kg_code import CodeGraphBuilder, EDGE_DECLARES
from std.testing import assert_equal


def main() raises:
    var b = CodeGraphBuilder()
    var errors = b.add_starlark("c//q/BUCK", 'cc(name = "a"\ncc(name = "b")\n')
    assert_equal(len(errors), 1)
    assert_equal(errors[0].line, 2)
    assert_equal(errors[0].column, 1)
    assert_equal(errors[0].message, "expected `)`, found `cc`")
    var declared = b.build().targets_of("c//q/BUCK", EDGE_DECLARES)
    assert_equal(len(declared), 1)
    assert_equal(declared[0], "c//q:b")
```

The parser and the lexer underneath `add_starlark` read one file, with no
graph:

```mojo module
from kg_code.starlark_lex import TOK_NAME, TOK_STRING, starlark_tokens
from kg_code.starlark_parse import StarlarkFile, parse_starlark
from std.testing import assert_equal


def main() raises:
    var f: StarlarkFile = parse_starlark(
        'load(":defs.bzl", lib = "mojo_library")\n'
        + 'lib(name = "a", srcs = ["a.mojo"])\n'
        + "def _helper(x, *args, **kwargs):\n    pass\n"
        + "r = rule(impl = _helper, doc = 'Builds.')\n"
    )
    assert_equal(f.loads[0].module, ":defs.bzl")
    assert_equal(f.loads[0].symbols[0], "mojo_library")
    assert_equal(f.loads[0].locals[0], "lib")
    assert_equal(f.targets[0].rule, "lib")
    assert_equal(f.targets[0].name, "a")
    assert_equal(f.targets[0].srcs[0], "a.mojo")
    assert_equal(f.defs[0].signature, "def _helper(x, *args, **kwargs)")
    assert_equal(f.rules[0].doc, "Builds.")
    assert_equal(len(f.errors), 0)

    var toks = starlark_tokens("x = 'a'\n", 0)
    assert_equal(toks[0].kind, TOK_NAME)
    assert_equal(toks[2].kind, TOK_STRING)
    assert_equal(toks[2].text, "a")
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/kg_code`, version 0.1.0 (`mopm.toml`). The library is `src/kg_code/`, its tests are `tests/`. It depends on arrow, byte_buffer and json, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.arrow >=0.1,<0.2`, `mojo-komira-ai.byte_buffer >=0.1,<0.2` and `mojo-komira-ai.json >=0.1,<0.2` as dependencies and holds none of those packages' files: installing `kg_code` installs them with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/kg_code:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.kg_code-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:kg_code` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
