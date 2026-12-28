# `scip_proto`

## Responsibility

A syntactic indexer of `.proto` files (proto2, proto3 and editions). It reads
a set of files and writes one [SCIP](https://github.com/sourcegraph/scip)
document per file, in
[`kg_scip`](https://github.com/komira-ai/komira/blob/main/src/kg_scip/README.md)'s
types: every message, field, enum, enum value, service and method the file
defines is a symbol, and every type a field, a map value, a method's request
or response, or an `extend` block names is an occurrence of the definition it
resolves to, in the same file or across the files' imports. It runs no
compiler and reads no file: the caller passes each file's import path and
text.

## API

Everything is exported from `scip_proto`:

- `index_proto_files(sources: List[ProtoSource]) raises -> ProtoIndex`.
- `ProtoSource` (`path`, `text`): one file. `path` is the path other files
  import it by, and its document's `relative_path`.
- `ProtoIndex`: `documents` (one `ScipDocument` per file, in the order given),
  `unresolved` (`ProtoUnresolved`: `path`, `range`, `name` as written,
  `reason`) and `missing_imports` (`ProtoMissingImport`: `path`,
  `import_path`, `range`).
- `PROTO_UNRESOLVED_NOT_FOUND`, `PROTO_UNRESOLVED_NOT_IMPORTED` and
  `PROTO_UNRESOLVED_NOT_A_TYPE`: why a type name is unresolved.
- `SCIP_PROTO_SCHEME` (`scip-proto`), `SCIP_PROTO_LANGUAGE` (`Protobuf`) and
  `SCIP_PROTO_POSITION_ENCODING` (1, UTF-8 bytes from the start of the line):
  what every document carries.
- `SCIP_PROTO_SYNTAX` and `SCIP_PROTO_INPUT`: the tokens the refusals begin
  with.

## Behaviour worth knowing

- A symbol is `scip-proto . . . <descriptors>`: the package's components as
  namespaces, then messages, enums and services as types (`#`), fields and
  enum values as terms (`.`), and methods as methods (`().`). An enum value is
  a term of its enum (`pkg/Color#RED.`), though protoc scopes it beside the
  enum. A proto full name is unique in a build, so a symbol is the same string
  in every document and every repository that defines or names it.
- The kinds are SCIP's: `Message` (28) for messages and groups, `Field` (15)
  for fields and extensions, `Enum` (11), `EnumMember` (12), `Interface` (21)
  for services and `Method` (26).
- A definition's occurrence is its name, with the `Definition` role and an
  enclosing range from its first token to its `;` or `}`. Its documentation is
  its leading comment: the `//` lines just above it, joined by newlines, with
  no blank line, block comment or code between.
- A type name resolves as protoc resolves it, seeing only its own file, the
  files that file imports (not with edition 2024's `import option`), and the
  files those import with `import public` (and so on through public imports). A name is looked up from its scope
  outward (a field's message, a method's service, an `extend` block's scope);
  a single name passes over anything that is not a message or an enum, and a
  dotted one stops at the first scope where its first part is a package,
  message, enum or service. A resolved type is an occurrence (no role) of the
  definition's symbol, and a field's symbol has a `type_definition`
  relationship to each type it names.
- A name that resolves to nothing, to a definition that is not a type, or only
  to a definition its file does not see is unresolved, not an occurrence. An
  import whose path is not among the files given is a missing import; the file
  is indexed all the same.
- `option` statements and `[...]` options (aggregate values too), `reserved`,
  `extensions`, `syntax` and `edition` statements are read past, not checked;
  the names they hold are neither symbols nor references.
- A file that does not lex or parse is refused with an error beginning
  `SCIP_PROTO_SYNTAX` that names the file, the line and the column; a set of
  files with an empty path or a path given twice is refused with one beginning
  `SCIP_PROTO_INPUT`.

## Examples

A message, its field and the nested enum the field names:

<!-- mojo-hidden
from std.testing import assert_equal
-->
```mojo
from kg_scip import SCIP_ROLE_DEFINITION
from scip_proto import ProtoSource, index_proto_files

var text = String(
    'syntax = "proto3";\n'
    + "package shop.v1;\n"
    + "\n"
    + "// An item for sale.\n"
    + "message Item {\n"
    + "  Kind kind = 1;\n"
    + "  enum Kind { KIND_UNSPECIFIED = 0; }\n"
    + "}\n"
)
var sources: List[ProtoSource] = [ProtoSource("shop/v1/item.proto", text)]
var index = index_proto_files(sources)
ref doc = index.documents[0]
assert_equal(doc.symbols[0].symbol, "scip-proto . . . shop/v1/Item#")
assert_equal(doc.symbols[0].documentation, ["An item for sale."])
assert_equal(doc.symbols[1].symbol, "scip-proto . . . shop/v1/Item#kind.")
assert_equal(doc.symbols[1].relationships[0].symbol, "scip-proto . . . shop/v1/Item#Kind#")
assert_equal(doc.occurrences[0].range, [Int32(4), 8, 12])
assert_equal(doc.occurrences[0].symbol_roles, SCIP_ROLE_DEFINITION)
```

A type in an imported file resolves to that file's symbol; one whose file is
not among those given is listed, with its import:

<!-- mojo-hidden
from std.testing import assert_equal
-->
```mojo
from scip_proto import PROTO_UNRESOLVED_NOT_FOUND, ProtoSource, index_proto_files

var sources: List[ProtoSource] = [
    ProtoSource("acme/money.proto", "package acme;\nmessage Money { int64 cents = 1; }\n"),
    ProtoSource(
        "acme/order.proto",
        String("package acme.order;\n")
        + 'import "acme/money.proto";\n'
        + 'import "google/protobuf/timestamp.proto";\n'
        + "message Order {\n"
        + "  acme.Money total = 1;\n"
        + "  google.protobuf.Timestamp at = 2;\n"
        + "}\n",
    ),
]
var index = index_proto_files(sources)
ref order = index.documents[1]
assert_equal(order.occurrences[3].symbol, "scip-proto . . . acme/Money#")
assert_equal(order.occurrences[3].range, [Int32(4), 2, 12])
assert_equal(index.unresolved[0].name, "google.protobuf.Timestamp")
assert_equal(index.unresolved[0].reason, PROTO_UNRESOLVED_NOT_FOUND)
assert_equal(index.missing_imports[0].import_path, "google/protobuf/timestamp.proto")
```

A service's methods, with options read past:

<!-- mojo-hidden
from std.testing import assert_equal
-->
```mojo
from scip_proto import ProtoSource, index_proto_files

var text = """package api;
message Req {}
message Resp {}
service Store {
  option deprecated = true;
  rpc Get(Req) returns (stream Resp) { option idempotency_level = NO_SIDE_EFFECTS; }
}
"""
var sources: List[ProtoSource] = [ProtoSource("api.proto", text)]
var index = index_proto_files(sources)
ref doc = index.documents[0]
assert_equal(doc.symbols[2].symbol, "scip-proto . . . api/Store#")
assert_equal(doc.symbols[2].kind, 21)
assert_equal(doc.symbols[3].symbol, "scip-proto . . . api/Store#Get().")
assert_equal(doc.symbols[3].kind, 26)
assert_equal(len(index.unresolved), 0)
```

A file that does not parse is refused where it stops:

<!-- mojo-hidden
from std.testing import assert_raises
-->
```mojo
from scip_proto import ProtoSource, index_proto_files

var sources: List[ProtoSource] = [ProtoSource("bad.proto", "message A {\n  int32 a = ;\n}\n")]
with assert_raises(contains="ScipProtoError.SYNTAX: bad.proto:2:13: expected a number, found `;`"):
    _ = index_proto_files(sources)
```

## Limits

- It is syntactic: it does not check what protoc checks beyond the grammar
  (field numbers, duplicate names, map key types, an rpc naming an enum). Two
  files that define the same full name both get its symbol.
- A proto2 group is the message it declares; the field the group implies is
  not a symbol. A oneof is not a symbol: its fields are fields of its message.
  Nor is the entry message protoc makes for a map field (`FooEntry`), so a
  type name that names one is unresolved.
- Documentation comes from `//` lines only; a `/* ... */` comment above a
  definition is not its documentation.
- Edition 2024's `export` and `local` are read past, not recorded; an
  `import option` is an import whose types the file does not see.
- The names in options (custom option extensions included) are not
  references, and an import is not an occurrence.
- In a string only the `\\`, `\"` and `\'` escapes are decoded; an import
  path written with another escape is compared as written.
- `path` is both the import path and the document's `relative_path`; a caller
  that roots its files elsewhere sets `relative_path` afterwards.
