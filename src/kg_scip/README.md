# `kg_scip`

## Responsibility

[SCIP](https://github.com/sourcegraph/scip) documents on the protobuf wire, and
the symbol id profile of the knowledge graph. SCIP is the interchange format of
a file's code index: which symbols the file defines and where each symbol
occurs. This package reads and writes the part of it the graph uses, with
SCIP's own field numbers (`scip.proto` at tag `v0.10.0`), on
[`protobuf`](https://github.com/komira-ai/komira/blob/main/src/protobuf/README.md).
The stored index of one file, its key and its canonical order are
[`kg_fileindex`](https://github.com/komira-ai/komira/blob/main/src/kg_fileindex/README.md).

## API

Everything is exported from `kg_scip`:

- `ScipDocument` (`relative_path`, `occurrences`, `symbols`, `language`,
  `position_encoding`), `ScipOccurrence` (`range`, `symbol`, `symbol_roles`,
  `enclosing_range`), `ScipSymbolInformation` (`symbol`, `documentation`,
  `relationships`, `kind`, `display_name`, `enclosing_symbol`) and
  `ScipRelationship` (`symbol`, `is_reference`, `is_implementation`,
  `is_type_definition`, `is_definition`). Each has `encode() -> List[UInt8]` and
  `decode(Span[UInt8, _]) raises`, and an `unknown_fields` list.
- `SCIP_ROLE_DEFINITION`, `SCIP_ROLE_IMPORT`, `SCIP_ROLE_WRITE_ACCESS`,
  `SCIP_ROLE_READ_ACCESS`, `SCIP_ROLE_GENERATED`, `SCIP_ROLE_TEST`,
  `SCIP_ROLE_FORWARD_DEFINITION`: the bits of `symbol_roles`.
- `ScipSymbol` (global: `scheme`, `manager`, `package_name`, `descriptors`; or
  `ScipSymbol.local(id)`), `ScipDescriptor` (`name`, `suffix`, `disambiguator`)
  and the `SCIP_SUFFIX_*` suffixes; `format_symbol_id` and `parse_symbol_id`.
- `WireField`, `next_field`, `keep_raw` and `read_string`: the field walk the
  decoders share, for a message of its own that carries a SCIP document (the
  header of a stored file index): the next field of a message with the offsets
  of its tag and its end, its bytes kept as they arrived, and a string field
  held to UTF-8, each refusal beginning `ScipError.MALFORMED`.
- `SCIP_MALFORMED` and `SCIP_SYMBOL_ID`, the tokens the refusals begin with.

## Behaviour worth knowing

- A field this package does not model (a document's `text`, an occurrence's
  typed ranges, syntax kind and diagnostics, a symbol's signature, any field a
  later SCIP adds) is kept as the bytes it arrived as and written back after
  the known fields, in arrival order. Decoding and encoding again loses
  nothing.
- Encoding is deterministic: known fields in field-number order, a field at its
  proto3 default left out, ranges packed. Decoding takes a repeated `int32`
  packed or not.
- A decode refuses, with an error that begins `ScipError.MALFORMED` and names
  the message and field: a length or value that runs past its message, a field
  number of 0 or above 2^29 - 1, a group or unassigned wire type, a known field
  with another wire type, and a string that is not well-formed UTF-8. It never
  reads past the message it is given.
- A symbol id is SCIP's symbol string with the version always `.`: an id
  names a symbol, not a release of it, so it does not change when the package
  version does, in one repository or across repositories. `ScipSymbol` has no
  version; `parse_symbol_id` refuses an id that holds one.
- There is one spelling per symbol: `parse_symbol_id` accepts exactly what
  `format_symbol_id` writes for the symbol it parsed, so two ids are the same
  symbol when they are the same string. A space in a scheme, manager or
  package name is doubled, an empty manager or package name is `.`, and a name
  is bare when it is all ASCII letters, digits and `_+-$`, and between
  backticks otherwise.

## Examples

A document encodes to the protobuf wire and decodes back:

<!-- mojo-hidden
from std.testing import assert_equal
-->
```mojo
from kg_scip import SCIP_ROLE_DEFINITION, ScipDocument, ScipOccurrence, ScipSymbolInformation

var doc = ScipDocument("app/point.mojo", "mojo")
doc.occurrences.append(ScipOccurrence([Int32(0), 7, 12], "scip-mojo . . . app/Point#", SCIP_ROLE_DEFINITION))
doc.symbols.append(ScipSymbolInformation("scip-mojo . . . app/Point#", 49, "Point"))

var bytes = doc.encode()
var back = ScipDocument.decode(Span(bytes))
assert_equal(back.relative_path, "app/point.mojo")
assert_equal(back.occurrences[0].range, [Int32(0), 7, 12])
assert_equal(back.symbols[0].display_name, "Point")
assert_equal(back.encode(), bytes)
```

A field the package does not model comes back as it was; here a document's
`text` (field 5):

<!-- mojo-hidden
from std.testing import assert_equal
-->
```mojo
from kg_scip import ScipDocument
from protobuf import pb_write_string_field

var wire = List[UInt8]()
pb_write_string_field(wire, 1, "a.py")
pb_write_string_field(wire, 5, "print(1)\n")
var doc = ScipDocument.decode(Span(wire))
assert_equal(doc.relative_path, "a.py")
assert_equal(doc.encode(), wire)
```

A symbol id formats and parses; one that holds a version is refused:

<!-- mojo-hidden
from std.testing import assert_equal, assert_raises
-->
```mojo
from kg_scip import (
    SCIP_SUFFIX_METHOD,
    SCIP_SUFFIX_NAMESPACE,
    SCIP_SUFFIX_TYPE,
    ScipDescriptor,
    ScipSymbol,
    format_symbol_id,
    parse_symbol_id,
)

var path: List[ScipDescriptor] = [
    ScipDescriptor("app", SCIP_SUFFIX_NAMESPACE),
    ScipDescriptor("Point", SCIP_SUFFIX_TYPE),
    ScipDescriptor("norm", SCIP_SUFFIX_METHOD),
]
var id = format_symbol_id(ScipSymbol("scip-mojo", "", "", path^))
assert_equal(id, "scip-mojo . . . app/Point#norm().")
assert_equal(parse_symbol_id(id).descriptors[1].name, "Point")
assert_equal(format_symbol_id(ScipSymbol.local("7")), "local 7")
with assert_raises(contains="a symbol id never holds a version"):
    _ = parse_symbol_id("scip-mojo . . 1.2.0 app/Point#")
```

A message of its own that carries a document walks its fields with
`next_field`, keeps the ones it does not know with `keep_raw` and reads text
with `read_string`:

<!-- mojo-hidden
from std.testing import assert_equal
-->
```mojo
from kg_scip import WireField, keep_raw, next_field, read_string
from protobuf import pb_write_string_field, pb_write_varint_field

var header = List[UInt8]()
pb_write_string_field(header, 2, "scip-python")
pb_write_varint_field(header, 9, 1)
var name = String()
var kept = List[UInt8]()
var pos = 0
while pos < len(header):
    var f: WireField = next_field(Span(header), pos, "header")
    pos = f.end
    if f.number == 2:
        name = read_string(Span(header), f, "header")
    else:
        keep_raw(Span(header), f, kept)
assert_equal(name, "scip-python")
assert_equal(kept, [UInt8(0x48), 0x01])
```

## Limits

- Only the fields listed in `document.mojo` are modelled; the rest of SCIP's
  `Index` (metadata, external symbols) is not read here.
- The ranges are not checked for shape (three or four elements); a reader
  takes what the indexer wrote.

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/kg_scip`, version 0.1.0 (`mopm.toml`). The library is `src/kg_scip/`, its tests are `tests/`. It depends on protobuf, a sibling directory (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.protobuf >=0.1,<0.2` as a dependency and holds none of that package's files: installing `kg_scip` installs it with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/kg_scip:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.kg_scip-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:kg_scip` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
