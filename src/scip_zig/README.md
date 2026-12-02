# `scip_zig`

## Responsibility

A syntactic [SCIP](https://github.com/sourcegraph/scip) indexer for Zig: the
definitions one Zig source file makes, read from its text alone, as a list and
as a SCIP document of
[`kg_scip`](https://github.com/komira-ai/komira/blob/main/src/kg_scip/README.md);
and for a set of files, the references of each, resolved through `@import`
chains and const aliases to the definitions of the set, or marked unresolved
with the reason, and counted. It indexes sources; it is not build tooling and
runs no compiler, so a name only evaluating the code would resolve (a member
of a generic type, of a `type` parameter) stays unresolved, and the index says
so.

The grammar it reads is that of Zig 0.12.0, `ZIG_LANGUAGE_VERSION`: the
default `zig` that [buildrules](https://github.com/komira-ai/buildrules) pins
(`rules/pins/hosts.bzl`; the later 0.15.2 it also pins builds some of its own
tools). 0.12.0 still has `usingnamespace`, which 0.15 removed. The hand-written
corpus of the language reference's declaration forms,
`tests/corpus/langref_forms.zig`, names the same version on its first line,
and a test holds the two equal.

## API

Everything is exported from `scip_zig`:

- `zig_definitions(relative_path, source, manager="", package_name="")`: the
  file's definitions, a `ZigDefinition` each (`name`, `kind`, `is_pub`,
  `symbol`, `enclosing_symbol`, `range`, `enclosing_range`, `signature`,
  `documentation`), in the order their names appear.
- `index_zig_file(relative_path, source, manager="", package_name="")`: the
  same definitions as a `ScipDocument`.
- `ZIG_FN`, `ZIG_STRUCT`, `ZIG_ENUM`, `ZIG_UNION`, `ZIG_OPAQUE`,
  `ZIG_ERROR_SET`, `ZIG_CONST`, `ZIG_VAR`, `ZIG_TEST`, `ZIG_USINGNAMESPACE`,
  `ZIG_FIELD`, `ZIG_ENUM_MEMBER`, `ZIG_ERROR_NAME`: the kinds;
  `zig_kind_name` spells one, `scip_kind_of` gives its SCIP
  `SymbolInformation.Kind`.
- `ZIG_LANGUAGE_VERSION`, `SCIP_ZIG_INDEXER` and `SCIP_ZIG_INDEXER_VERSION`
  (the indexer id and version a stored file index is keyed by), and
  `SCIP_ZIG_SCHEME`, the scheme of every symbol.
- `SCIP_ZIG_SYNTAX` and `SCIP_ZIG_PATH`, the tokens the refusals begin with.
- `zig_index_files(sources, manager="", package_name="")`: for a list of
  `ZigSource` (`relative_path`, `text`), a `ZigFileIndex` per file in the
  order given: `relative_path`, `definitions` (as `zig_definitions`),
  `references` (a `ZigReference` each: `name`, `symbol`, `unresolved`,
  `range`), `resolved_count()` and `unresolved_count(reason=0)`.
- `ZIG_UNRESOLVED_COMPTIME`, `ZIG_UNRESOLVED_VALUE`,
  `ZIG_UNRESOLVED_INFERRED`, `ZIG_UNRESOLVED_EXTERNAL`,
  `ZIG_UNRESOLVED_UNDECLARED`: why a reference is unresolved;
  `zig_unresolved_name` spells one.
- `zig_file_document(index)`: one file's definitions and references as a
  `ScipDocument`; `index_zig_files(sources, manager="", package_name="")`: the
  document of each file of a set.
- `zig_unresolved_report(indexes)`: a tab-separated table of each file's
  references, resolved, unresolved, the unresolved share and the unresolved by
  reason, with a total row.
- `run_unresolved_report(args)`: the `unresolved_report` program's command
  line (`--dir <dir> --prefix <prefix> --out <file>`, given without the
  program name): the files `<dir>/files.txt` lists, indexed as one set under
  `<prefix>`, and their `zig_unresolved_report` table written to `<file>`. A
  missing flag or a file it cannot read raises an error beginning
  `unresolved_report: ` that names it.

## Behaviour worth knowing

- What is a definition: every member of the file and of every container
  literal (`struct`, `enum`, `union`, `opaque`, `error{...}`) wherever it
  stands: `fn`, `const` and `var` with any of `extern`, `export`, `inline`,
  `noinline`, `threadlocal`; test blocks, named, doctests and unnamed;
  `usingnamespace`; fields, comptime fields and tuple fields (named `0`, `1`,
  ...), enum members (not the non-exhaustive `_`) and error names. A local
  `const` in a block is a definition only when its value is a container
  literal, so a generic type's members and a function's local types are
  indexed and its other locals are not. A comptime block, in a container or
  in a block, is not read.
- A `const` whose value is a container literal (after `extern` or `packed`)
  is that container's kind; any other is a constant.
- `is_pub` is true when another file can reach the definition through its
  container: a declaration with `pub`, and every field, enum member and error
  name. A declaration without `pub` and every test block are private.
- The symbol is `scip-zig <manager> <package> .` then a namespace per segment
  of the relative path, then one descriptor per enclosing definition and its
  own: a function `name().`, a container `Name#`, anything else `name.`, a
  test block `` `test "name"`: ``, `` `test name`: `` or `` `test #n`: `` (the
  n-th unnamed test of its container, from 0) and a usingnamespace
  `` `usingnamespace #n`: ``. Two container literals with no name of their
  own under one definition (two parameters `a: struct { x: u8 }` and
  `b: struct { x: u8 }`) give their members the same symbol.
- In the SCIP document each definition is an occurrence of its name (its
  `test` or `usingnamespace` keyword when it has none) with the role
  `SCIP_ROLE_DEFINITION`, and `SCIP_ROLE_TEST` too for a test block; the
  enclosing range is the whole definition. Its symbol's documentation is the
  signature in a `zig` code block, which shows `pub`, then the doc comment.
  Positions are UTF-8 bytes from the line start.
- Text it cannot read the declarations of is refused, never indexed in part:
  an error beginning `SCIP_ZIG_SYNTAX` names the line, the column and what is
  wrong (an unclosed literal or bracket, a byte that starts no token, a
  member that is not a declaration or a field). A relative path that is
  empty, absolute or has an empty, `.` or `..` segment is refused with
  `SCIP_ZIG_PATH`, and a manager or package name that is `.` or begins or
  ends with a space, or an empty quoted name `@""`, with kg_scip's
  `SCIP_SYMBOL_ID`. A UTF-8 byte order mark at the start is skipped.
- A reference is a use of a name that is not a definition's name, a
  binding's (a parameter, a local `const` or `var` that holds no container, a
  `|payload|`) or a label, and not a use of a binding, a primitive (`u8`,
  `type`, `true`, ...) or `_`. A bare name refers to what the innermost
  scope holding it declares (blocks, parameter lists, payloads, then each
  container literal around it, then the file), so a parameter named like a
  declaration elsewhere is no reference to it, and a container's fields are no
  bare names.
- `X.name` is the member `name` of what `X` stands for, read from the syntax
  alone: `@import("p.zig")` is the file at `p.zig` from the importing file's
  directory when it is one of the set; `@This()` the container whose braces
  hold it; a container itself; a const or var its declared type, else its
  value when that is a chain of names, members, calls, indexes, `.?` and `.*`
  (after an optional `try`) or `T{...}`; a field or parameter its declared
  type through `*`, `?`, `const` and `align(...)`; a call of a function its
  return type past the error set. `T{ .name = ... }` names a field of `T`.
- An unresolved reference has an empty `symbol` and its reason, tried in this
  order: comptime (a member of a call of a function returning `type`, of a
  call of anything else, of a builtin other than `@import` and `@This`, of a
  `type` or `anytype` parameter, of a container-level const whose value is no
  chain), value (a member of a value whose type is no container by name: a
  slice, a payload, a literal, a function), inferred (`.name` without `T{`
  before it, and `error.Name`), external (through an import of a module such
  as `std` or of a file not in the set) and undeclared (no scope or container
  declares it; a name a `usingnamespace` brings in is undeclared). A member of
  an unresolved name is unresolved for the same reason.
- In `zig_file_document` the definitions come first, as in `index_zig_file`,
  then one occurrence per reference with no role: a resolved one has its
  definition's symbol, an unresolved one the local symbol
  `local unresolved_<reason>`, and the document has one SymbolInformation for
  each such symbol it uses, saying why. The counts can be read back from the
  document.
- A set refuses what `zig_definitions` refuses for any of its files, the
  message followed by ` (in <relative_path>)`, and a path given twice, with
  `SCIP_ZIG_PATH`. `index_zig_file` writes definitions only, as it did; the
  indexer version is `0.2.0` since the references were added.

## Examples

The definitions of a file, with their symbols and visibility:

<!-- mojo-hidden
from std.testing import assert_equal, assert_false, assert_true
-->
```mojo
from scip_zig import ZIG_FIELD, ZIG_FN, ZIG_STRUCT, zig_definitions

var src = String(
    "pub const Point = struct {\n"
    "    x: f32,\n"
    "    fn norm(self: Point) f32 {\n"
    "        return self.x;\n"
    "    }\n"
    "};\n"
)
var defs = zig_definitions("geo/point.zig", src)
assert_equal(len(defs), 3)
assert_equal(defs[0].kind, ZIG_STRUCT)
assert_equal(defs[0].symbol, "scip-zig . . . geo/`point.zig`/Point#")
assert_equal(defs[0].signature, "pub const Point = struct")
assert_true(defs[0].is_pub)
assert_equal(defs[1].kind, ZIG_FIELD)
assert_equal(defs[1].symbol, "scip-zig . . . geo/`point.zig`/Point#x.")
assert_equal(defs[2].kind, ZIG_FN)
assert_equal(defs[2].enclosing_symbol, defs[0].symbol)
assert_false(defs[2].is_pub)
```

The SCIP document of a file; a test block has the test role:

<!-- mojo-hidden
from std.testing import assert_equal
-->
```mojo
from kg_scip import SCIP_ROLE_DEFINITION, SCIP_ROLE_TEST
from scip_zig import (
    SCIP_ZIG_INDEXER,
    SCIP_ZIG_INDEXER_VERSION,
    SCIP_ZIG_SCHEME,
    ZIG_LANGUAGE_VERSION,
    ZIG_TEST,
    index_zig_file,
    scip_kind_of,
    zig_kind_name,
)

var doc = index_zig_file("math.zig", 'pub fn add() void {}\ntest "add" {}\n', "zig", "math")
assert_equal(doc.occurrences[0].symbol, "scip-zig zig math . `math.zig`/add().")
assert_equal(doc.occurrences[0].range, [Int32(0), 7, 10])
assert_equal(doc.occurrences[1].symbol_roles, SCIP_ROLE_DEFINITION | SCIP_ROLE_TEST)
assert_equal(doc.symbols[0].documentation[0], "```zig\npub fn add() void\n```")
assert_equal(zig_kind_name(ZIG_TEST), "test")
assert_equal(doc.symbols[1].kind, scip_kind_of(ZIG_TEST))
assert_equal(ZIG_LANGUAGE_VERSION, "0.12.0")
assert_equal(SCIP_ZIG_SCHEME, "scip-zig")
assert_equal(SCIP_ZIG_INDEXER, "scip-zig")
assert_equal(SCIP_ZIG_INDEXER_VERSION, "0.2.0")
```

The references of a set of files: an `@import` chain through a const alias
resolves to the file that defines the name, `std` is external and a member of
a generic type is comptime; the counts and the report say how many resolved:

<!-- mojo-hidden
from std.testing import assert_equal, assert_true
-->
```mojo
from scip_zig import (
    ZIG_UNRESOLVED_COMPTIME,
    ZIG_UNRESOLVED_EXTERNAL,
    ZIG_UNRESOLVED_INFERRED,
    ZIG_UNRESOLVED_UNDECLARED,
    ZIG_UNRESOLVED_VALUE,
    ZigFileIndex,
    ZigReference,
    ZigSource,
    index_zig_files,
    zig_file_document,
    zig_index_files,
    zig_unresolved_name,
    zig_unresolved_report,
)

var sources: List[ZigSource] = [
    ZigSource(
        "app/main.zig",
        "const std = @import(\"std\");\n"
        + "const geo = @import(\"../lib/geo.zig\");\n"
        + "fn List(comptime T: type) type {\n"
        + "    return struct { items: []T };\n"
        + "}\n"
        + "pub fn main() void {\n"
        + "    const p = geo.Point{ .x = 1 };\n"
        + "    _ = p.x;\n"
        + "    _ = List(u8).init;\n"
        + "    std.debug.print(\"\", .{});\n"
        + "}\n",
    ),
    ZigSource("lib/geo.zig", "pub const Point = struct { x: f32 };\n"),
]
var indexes = zig_index_files(sources)
var app: ZigFileIndex = indexes[0].copy()
var point: ZigReference = app.references[1].copy()
assert_equal(point.name, "Point")
assert_equal(point.symbol, "scip-zig . . . lib/`geo.zig`/Point#")
assert_equal(app.references[2].symbol, "scip-zig . . . lib/`geo.zig`/Point#x.")
assert_equal(app.references[3].symbol, "scip-zig . . . lib/`geo.zig`/Point#x.")
assert_equal(app.references[5].name, "init")
assert_equal(app.references[5].unresolved, ZIG_UNRESOLVED_COMPTIME)
assert_equal(app.references[7].unresolved, ZIG_UNRESOLVED_EXTERNAL)
assert_equal(app.resolved_count(), 6)
assert_equal(app.unresolved_count(), 3)
assert_equal(app.unresolved_count(ZIG_UNRESOLVED_EXTERNAL), 2)
assert_equal(zig_unresolved_name(ZIG_UNRESOLVED_VALUE), "value")
assert_equal(zig_unresolved_name(ZIG_UNRESOLVED_INFERRED), "inferred")
assert_equal(zig_unresolved_name(ZIG_UNRESOLVED_UNDECLARED), "undeclared")

var doc = zig_file_document(app)
assert_equal(doc.occurrences[len(app.definitions) + 7].symbol, "local unresolved_external")
assert_equal(index_zig_files(sources)[0].encode(), doc.encode())
assert_true(
    "app/main.zig\t9\t6\t3\t33.3%\t1\t0\t0\t2\t0\n" in zig_unresolved_report(indexes)
)
```

Text whose declarations cannot be read is refused by name:

<!-- mojo-hidden
from std.testing import assert_raises
-->
```mojo
from scip_zig import SCIP_ZIG_PATH, SCIP_ZIG_SYNTAX, zig_definitions

with assert_raises(contains=SCIP_ZIG_SYNTAX + ": line 1 column 18: `{` is never closed"):
    _ = zig_definitions("a.zig", "const S = struct {")
with assert_raises(contains=SCIP_ZIG_PATH):
    _ = zig_definitions("../a.zig", "const a = 1;")
```

## Tests

The welded tests in `tests/` run with the library
(`//src/scip_zig:scip_zig[tests]`), and each file's header lists the cases it
holds. Two of them read files the build stages:

- `test_grammar_corpus_from_zig_langref_forms` reads
  `tests/corpus/langref_forms.zig`, a hand-written corpus of the declaration
  forms, which `:corpus_parses` checks with Zig's own parser.
- `test_buildrules_sample_resolves` reads `:buildrules_sample`: the Zig files
  `_BUILDRULES_SAMPLE` names in `BUCK`, taken from the `cli` package of the
  pinned `buildrules` cell through its public `:scrub_files` target and staged
  as one directory with `files.txt`. No file of it is copied here.

`:buildrules_unresolved` runs the `unresolved_report` program
(`unresolved_report/main.mojo`, which passes `--dir`, `--prefix` and `--out`
to `run_unresolved_report`; `test_unresolved_report_cli` holds that function)
over the same sample. Its output, `report.tsv`, is the table
`zig_unresolved_report` writes: each file's references, how many resolved,
how many are unresolved and for which reason, and the total.
