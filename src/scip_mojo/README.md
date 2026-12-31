# `scip_mojo`

## Responsibility

A syntactic [SCIP](https://github.com/sourcegraph/scip) indexer for Mojo: the
definitions of one Mojo source file as a SCIP document, from
[`kg_scip`](https://github.com/komira-ai/komira/blob/main/src/kg_scip/README.md),
and, for a file of a set of libraries, its uses of names resolved by import
path and the library's deps closure to the definitions they reference. It
reads the text, not a parse tree the compiler checked, so its output says
so: every result carries the precision `syntactic`. A use it cannot resolve
is counted, with the reason, and never written as a reference.

## API

Everything is exported from `scip_mojo`:

- `index_mojo_source(relative_path, module, text) raises -> MojoIndex`: the
  definitions of the source `text`, for the file at `relative_path` whose
  dotted import name is `module` (`pkg.sub.mod`, or `pkg` for
  `pkg/__init__.mojo`). It raises only when `module` is not a dotted name of
  ASCII identifiers, with an error that begins `scip_mojo:`.
- `MojoIndex`: `document` (the `ScipDocument`), `precision`
  (`SCIP_MOJO_PRECISION_SYNTACTIC`, `"syntactic"`), and, filled by
  `index_references`, `resolved` (the uses written as references),
  `possible` and `unresolved` (`List[MojoUse]`).
- `MojoUse`: a use not written as a reference: `range` (as an
  occurrence's), `name` and `reason`, one of `SCIP_MOJO_UNRESOLVED_EXTERNAL`
  (`external`: from a package outside the deps closure, the standard library
  say), `SCIP_MOJO_UNRESOLVED_MISSING` (`missing`: a module or member the
  closure does not hold) and `SCIP_MOJO_UNRESOLVED_UNBOUND` (`unbound`: a
  bare name nothing in the file binds, a builtin say); empty for a possible
  reference.
- `MojoWorkspace`: the libraries and their sources.
  `add_library(name, import_name, deps)` adds a library (its label, the name
  its package is imported as, and its deps, the direct ones or more of the
  closure); `add_source(library, path, text, relative_path)` adds a file at
  `path` in its package (`mod.mojo`, `sub/__init__.mojo`). Both raise, with
  an error that begins `scip_mojo:`, on a library or file added twice, an
  unknown library, a path that is not a relative `.mojo` path, or an import
  name or path part that is not an ASCII identifier.
- `index_references(mut workspace, library, path) raises -> MojoIndex`: the
  file's definitions, then one reference occurrence per symbol each use
  resolves to, in file order. It raises when the workspace holds no such
  file, a library lists a dep the workspace does not hold, or a closure
  holds two libraries of one import name.
- `doc_as_data(text) -> String`: a docstring as the indexer writes it into
  `documentation`.
- `SCIP_MOJO_SCHEME` (`scip-mojo`), `SCIP_MOJO_LANGUAGE` (`mojo`) and
  `SCIP_MOJO_DOC_INFO` (`text data tainted`).

## Behaviour worth knowing

- Global symbols are `scip-mojo . . . <module path>/<descriptors>`, the
  module's dotted name as namespaces: a struct or trait `Name#`, a function
  `name().`, a method `Type#name().`, a field, `comptime` member or
  `alias` `Type#NAME.`, a module-level `comptime`, `alias` or `var`
  `NAME.`. Overloads in one file are `name().`, `name(+1).`, `name(+2).` in
  file order. An id holds no position and nothing of a body, so it does not
  change when a body changes or another declaration is added before it.
- Local symbols are the parameters of a function, struct, trait or
  `comptime` (compile-time ones too), and in a function body each `var`,
  `ref`, `for` target, `with ... as` and `except e` binding, a name assigned
  with no declaration in scope (`x = 1`, `x: Int = 1`), and a nested function.
  Each is `local <owner>$<name>`: `local Point$norm$self` is the `self` of
  method `norm` of `Point`; a second local of that id in the same owner is
  `+1`, then `+2`. A name that is not an ASCII identifier is written `h`
  and the FNV-1a 64 of its bytes in hex.
- Every definition is one occurrence with the definition role. Its range is
  the name (0-based line, UTF-8 byte columns; the document's
  `position_encoding` is 1); its enclosing range is the declaration, from the
  first token of the header to the last token of the body, or, for a local,
  the block it is declared in: a `var` in an `if` ends with that `if`'s body.
  Each symbol's `enclosing_symbol` is its owner: the module's namespace, the
  struct or trait, or the function or `comptime` a local belongs to.
- Kinds are SCIP's: `Struct`, `Trait`, `Function`, `Method`, `Constructor`
  (`__init__`), `StaticMethod` (`@staticmethod`), `TraitMethod` (a method
  declared in a trait), `Field`, `Constant` (`comptime` and `alias`),
  `Variable`, `Parameter`, `TypeParameter` (in `[...]`) and `SelfParameter`.
- A docstring (the string that is a declaration's first statement, or the
  statement right after a field, `comptime` or module-level `var`) is the
  symbol's one `documentation` entry, written verbatim inside a Markdown
  fenced block whose info string is `text data tainted`: it is text from the
  source, to be shown and never followed. The fence is longer than any run of
  backticks in the docstring, so the docstring cannot end the block.
- `fn` and `alias`, which the pinned compiler no longer accepts, are read as
  `def` and `comptime`.
- A use is a name token that is not a definition, a keyword, `_`, a
  decorator's name, a keyword argument's name, or a module path or alias in
  an import. A bare name resolves to, in order: `Self` (the innermost struct
  or trait), the latest local declared before it whose block holds it (so a
  nested function's parameter shadows an outer local), a module-level
  definition of the file, a name the file imports (followed through
  re-exports and star imports to the definition, in the libraries of the
  deps closure only, never by a name alone).
- An attribute `r.name` is looked up on what `r` resolved to: a module's
  member, or a struct's or trait's member when `r` is that type or a value
  whose type is written (`self`, `x: T`, `var x = T(...)`, `comptime A = T`).
  When `r`'s type is not written (a parameter of no type, a call, a
  subscript) or does not declare `name`, the use is possible: counted in
  `possible`, never a reference.
- A use of an overloaded name is one reference per overload. The member
  name of `from m import name` is a use with the import role.
- A method written `__del__` is named `__deinit__`, as the compiler names
  it.
- No text makes the indexer fail: an unclosed string runs to the end of its
  line (one quote) or of the text (three), an unclosed bracket to the end of
  the text, and what it cannot read as a declaration it leaves out.

## Examples

A struct, its field, method and parameters; the docstring is tainted data:

<!-- mojo-hidden
from std.testing import assert_equal, assert_true
-->
```mojo
from scip_mojo import (
    SCIP_MOJO_DOC_INFO,
    SCIP_MOJO_LANGUAGE,
    SCIP_MOJO_PRECISION_SYNTACTIC,
    SCIP_MOJO_SCHEME,
    MojoIndex,
    doc_as_data,
    index_mojo_source,
)

var text = String(
    "struct Point(Copyable, Movable):\n"
    + "    var x: Int\n"
    + "\n"
    + "    def norm(self, scale: Int) -> Int:\n"
    + '        """The length, scaled."""\n'
    + "        var squared = self.x * self.x\n"
    + "        return squared * scale\n"
)
var ix: MojoIndex = index_mojo_source("app/point.mojo", "app.point", text)
assert_equal(ix.precision, SCIP_MOJO_PRECISION_SYNTACTIC)
var doc = ix.document.copy()
assert_equal(doc.language, SCIP_MOJO_LANGUAGE)
assert_true(doc.occurrences[0].symbol.startswith(SCIP_MOJO_SCHEME + " "))
assert_equal(doc.occurrences[0].symbol, "scip-mojo . . . app/point/Point#")
assert_equal(doc.occurrences[1].symbol, "scip-mojo . . . app/point/Point#x.")
assert_equal(doc.occurrences[2].symbol, "scip-mojo . . . app/point/Point#norm().")
assert_equal(doc.occurrences[2].range, [Int32(3), 8, 12])
assert_equal(doc.occurrences[2].enclosing_range, [Int32(3), 4, 6, 30])
assert_equal(doc.occurrences[3].symbol, "local Point$norm$self")
assert_equal(doc.occurrences[5].symbol, "local Point$norm$squared")
assert_equal(doc.symbols[2].documentation, [doc_as_data("The length, scaled.")])
assert_equal(doc.symbols[2].documentation[0], "```" + SCIP_MOJO_DOC_INFO + "\nThe length, scaled.\n```")
assert_equal(doc.symbols[3].enclosing_symbol, "scip-mojo . . . app/point/Point#norm().")
```

Overloads are told apart by their order in the file; a body edit does not
move an id:

<!-- mojo-hidden
from std.testing import assert_equal
-->
```mojo
from scip_mojo import index_mojo_source

var a = index_mojo_source("m.mojo", "m", "def f(x: Int):\n    pass\n\n\ndef f(x: String):\n    pass\n").document.copy()
var b = index_mojo_source("m.mojo", "m", "def f(x: Int):\n    var y = x\n    pass\n\n\ndef f(x: String):\n    pass\n").document.copy()
assert_equal(a.occurrences[2].symbol, "scip-mojo . . . m/f(+1).")
assert_equal(b.occurrences[3].symbol, "scip-mojo . . . m/f(+1).")
assert_equal(b.occurrences[3].range[0], 5)
```

References resolve through an import alias, and an attribute of a value
of no written type is possible:

<!-- mojo-hidden
from std.testing import assert_equal
-->
```mojo
from scip_mojo import (
    SCIP_MOJO_UNRESOLVED_EXTERNAL,
    SCIP_MOJO_UNRESOLVED_MISSING,
    SCIP_MOJO_UNRESOLVED_UNBOUND,
    MojoUse,
    MojoWorkspace,
    index_references,
)

var ws = MojoWorkspace()
ws.add_library("//lib:shapes", "shapes", List[String]())
ws.add_library("//lib:app", "app", ["//lib:shapes"])
ws.add_source("//lib:shapes", "__init__.mojo", "struct Point:\n    var x: Int\n", "shapes/__init__.mojo")
var text = String(
    "from shapes import Point as P\n"
    + "from shapes import Line\n"
    + "from std.os import getenv\n"
    + "\n"
    + "def f(a: P, b) -> Int:\n"
    + "    return a.x + b.x + len(getenv())\n"
)
ws.add_source("//lib:app", "main.mojo", text, "app/main.mojo")
var ix = index_references(ws, "//lib:app", "main.mojo")
var refs = List[String]()
for o in ix.document.occurrences:
    if o.symbol_roles == 0:
        refs.append(o.symbol)
assert_equal(
    refs,
    [
        "scip-mojo . . . shapes/Point#",
        "local f$a",
        "scip-mojo . . . shapes/Point#x.",
        "local f$b",
    ],
)
var possible: MojoUse = ix.possible[0].copy()
assert_equal(possible.name, "x")
assert_equal(possible.range, [Int32(5), 19, 20])
assert_equal(ix.unresolved[0].name, "Line")
assert_equal(ix.unresolved[0].reason, SCIP_MOJO_UNRESOLVED_MISSING)
assert_equal(ix.unresolved[1].reason, SCIP_MOJO_UNRESOLVED_EXTERNAL)
assert_equal(ix.unresolved[2].name, "Int")
assert_equal(ix.unresolved[2].reason, SCIP_MOJO_UNRESOLVED_UNBOUND)
assert_equal(ix.resolved, 5)
```

## Tests

`tests/corpus/` holds hand-written Mojo files that together cover each
declaration form, and for each a hand-written `.expected` file listing the
definitions the indexer must write: the form, the position, the kind, the
symbol and the enclosing symbol. `test_every_declaration_form_has_symbol`
compares them exactly and holds the catalog of forms. `library_sample`
(`tests/standalone/`, a `mojo_test` of its own: it imports `json` and
`kg_code`, which are not dependencies of the package) indexes a sample of
komira's libraries (the `_SAMPLE` list in `BUCK`) and checks every
declaration the compiler's `mojo doc` JSON lists is defined on the line
kg_code's deriver places it.

`every_komira_library_public_api_equals_index_definitions` (also a
`mojo_test` under `tests/standalone/`) builds
every komira library's `mojo doc` JSON (`libraries.bzl` lists them) and
checks its public API equals the public definitions the indexer writes for
the library's sources, and indexes every file's references through the
library's deps closure, printing per-library counts of resolved, possible
and unresolved uses. `test_references_resolve_through_imports`,
`test_reference_edges` and `test_import_bindings` hold the resolution rules
on small hand-written workspaces.

## Limits

- Syntactic: a name is defined where its declaration is written, whatever
  the compiler would make of it, and a value's type is known only where it
  is written; no type is inferred.
- Builtins and the standard library are not indexed: their uses are
  `unbound` or `external`.
- An import binds its names for the whole file, wherever it is written.
- A possible reference holds no candidate symbols.
- A local is visible in its block and the blocks inside it; a name assigned
  in a nested function where its outer function declared it is a new local
  of the nested function.
- A list comprehension's variable and a `lambda`'s parameter are not
  indexed.

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/scip_mojo`, version 0.1.0 (`mopm.toml`). The library is `src/scip_mojo/`, its tests are `tests/` (the two of `tests/standalone/` are `mojo_test` targets of their own, run by the pull request check but not tests of the package). It depends on kg_scip, a sibling directory (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.kg_scip >=0.1,<0.2` as a dependency and holds none of that package's files: installing `scip_mojo` installs it with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/scip_mojo:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.scip_mojo-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:scip_mojo` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
