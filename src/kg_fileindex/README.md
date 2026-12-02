# `kg_fileindex`

## Responsibility

The stored index of one file. A file's index depends only on the file's bytes
and on what indexed it, so it is keyed by exactly that: the digest of the
file's blob, the indexer's id and version, and the digest of the language
configuration the indexer ran with. A file that is unchanged, renamed or
reverted to bytes it had before finds the index it had; a new indexer version
or configuration does not. The stored object is a header (the key and the
digest of the indexer set) followed by one SCIP document from
[`kg_scip`](https://github.com/komira-ai/komira/blob/main/src/kg_scip/README.md),
in one canonical order, so the same index is the same bytes on every host.

## API

Everything is exported from `kg_fileindex`:

- `Sha256Digest`: 32 bytes. `Sha256Digest.of(bytes)`, `Sha256Digest(span)`,
  `Sha256Digest.from_hex(text)`, `hex()`, `bytes()`, `==` and `!=`.
- `FileIndexKey(blob_digest, indexer_id, indexer_version,
  language_config_digest)`, with `encode()` (its bytes) and `digest()` (the
  SHA-256 of them, the name a store files the index under).
- `IndexerRef(id, version)` and `indexer_set_digest(indexers)`: the digest of
  a set of indexers, the same in any order.
- `FileIndexObject(key, indexer_set_digest, document)`, with `encode()`,
  `digest()` and `FileIndexObject.decode(span)`; `header_unknown_fields`.
- `canonicalize_document(document)`: the document in the canonical order.
- `FILE_INDEX_FORMAT_VERSION` and `FILE_INDEX_MALFORMED`, the token every
  refusal begins with.

## Behaviour worth knowing

- The object's bytes are `KGFI`, a version byte (1), the header's length as a
  varint, the header (a protobuf message: 1 blob digest, 2 indexer id,
  3 indexer version, 4 language config digest, 5 indexer set digest), and then
  the SCIP document to the end. A header field a reader does not know is kept
  and written back, so later fields are added without a new version.
- The canonical order: occurrences by range (element by element, a shorter
  range before one it is a prefix of), then symbol id, then roles, then
  enclosing range; symbols by symbol id; each symbol's relationships by symbol
  id; ties by the element's own encoding. Duplicates are kept. A new object
  and a decoded one both hold the document in this order.
- The key's bytes are the same four fields as the header's first four; the key
  holds no path, so the index of a file does not depend on its name.
- The indexer set digest sorts the (id, version) pairs by id and refuses an
  empty set, an empty id or version, and an id listed twice.
- A decode refuses, with an error that begins `FileIndexError.MALFORMED`: an
  object shorter than its magic, a wrong magic or version, a header length cut
  off or past the end, a header field missing, of the wrong wire type or
  malformed, a digest that is not 32 bytes, an empty indexer id or version,
  and a document that does not decode (its `ScipError.MALFORMED` text follows).

## Examples

An index is stored and read back; a new indexer version is a new key:

<!-- mojo-hidden
from std.testing import assert_equal, assert_true
-->
```mojo
from kg_fileindex import FileIndexKey, FileIndexObject, IndexerRef, Sha256Digest, indexer_set_digest
from kg_scip import SCIP_ROLE_DEFINITION, ScipDocument, ScipOccurrence

var source: List[UInt8] = [0x78, 0x20, 0x3D, 0x20, 0x31, 0x0A]  # "x = 1\n"
var config: List[UInt8] = [0x5B, 0x70, 0x79, 0x5D]  # "[py]"
var key = FileIndexKey(Sha256Digest.of(Span(source)), "scip-python", "0.6.0", Sha256Digest.of(Span(config)))
var indexers: List[IndexerRef] = [IndexerRef("scip-python", "0.6.0")]

var doc = ScipDocument("a.py", "python")
doc.occurrences.append(ScipOccurrence([Int32(0), 0, 1], "local 0", SCIP_ROLE_DEFINITION))
var stored = FileIndexObject(key.copy(), indexer_set_digest(indexers), doc).encode()

var back = FileIndexObject.decode(Span(stored))
assert_equal(back.key.indexer_version, "0.6.0")
assert_equal(back.document.occurrences[0].symbol, "local 0")
assert_equal(back.encode(), stored)

var newer = FileIndexKey(key.blob_digest.copy(), "scip-python", "0.6.1", key.language_config_digest.copy())
assert_true(newer.digest() != key.digest())
```

The same index listed in another order is the same bytes:

<!-- mojo-hidden
from std.testing import assert_equal
-->
```mojo
from kg_fileindex import canonicalize_document
from kg_scip import ScipDocument, ScipOccurrence

var a = ScipDocument("a.py", "python")
a.occurrences.append(ScipOccurrence([Int32(3), 0, 1], "local 1"))
a.occurrences.append(ScipOccurrence([Int32(0), 0, 1], "local 0"))
var b = ScipDocument("a.py", "python")
b.occurrences.append(ScipOccurrence([Int32(0), 0, 1], "local 0"))
b.occurrences.append(ScipOccurrence([Int32(3), 0, 1], "local 1"))
assert_equal(canonicalize_document(a).encode(), canonicalize_document(b).encode())
assert_equal(canonicalize_document(a).occurrences[0].symbol, "local 0")
```
