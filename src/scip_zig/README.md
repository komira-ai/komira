# `scip_zig`

## Responsibility

A syntactic [SCIP](https://github.com/sourcegraph/scip) indexer for Zig: the
definitions one Zig source file makes, read from its text alone, as a list and
as a SCIP document of
[`kg_scip`](https://github.com/komira-ai/komira/blob/main/src/kg_scip/README.md).
It indexes sources; it is not build tooling, runs no compiler and resolves no
import.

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
assert_equal(SCIP_ZIG_INDEXER_VERSION, "0.1.0")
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
