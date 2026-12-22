# Test fixtures

Copies of tierstore's tree list and tree manifest fixtures, byte for byte.
komira never reads the tierstore repository at build time; these copies are
what the tests of this package read. A test pins each current fixture by its
SHA-256; `tree_list_l2_newer.bin` is pinned by equality with the bytes a test
builds from `tree_list_l2.bin`, and `tree_list_v2_newer.bin` by the same tree
read from it as from `tree_list_v2.bin`.

| File | Origin in komira-ai/tierstore | SHA-256 |
|---|---|---|
| `tree_list_l2.bin` | `crates/tierstore-list/tests/fixtures/tree_list_l2.bin` | `89b51ed94139d6c0118ae75b5c803f69f7ec6681cc0559057a42118ad605e618` |
| `tree_list_l2_newer.bin` | `crates/tierstore-list/tests/fixtures/tree_list_l2_newer.bin` | `f72e45cf545e9724b86d910a3acfd5727ebab29f94ccfccd531a6980bcc33da8` |
| `tree_list_v1.jsonl` | `crates/tierstore/tests/stored_formats/fixtures/tree_list_v1.jsonl` | `023648314980adbd93d7c8645877befef1fe92c36b0cd3cc61d84ec2e31f1c40` |
| `tree_list_v1_newer.jsonl` | `crates/tierstore/tests/stored_formats/fixtures/tree_list_v1_newer.jsonl` | `5bca3ac6856eea5726d3bb6cc39ea9d5f428d206dd9c2a4b9a8ee8bdb6b7d3e2` |
| `tree_list_v2.bin` | `crates/tierstore/tests/stored_formats/fixtures/tree_list_v2.bin` | `fec08016bb468cc39dc5155cada5ebfe6806cdb10b5d0cb58b7df724f6ac72dc` |
| `tree_list_v2_newer.bin` | `crates/tierstore/tests/stored_formats/fixtures/tree_list_v2_newer.bin` | `6faa85ba5a2ff64d2f6fbda3974ee89c8aa21296e15ae8c0b28d497a4dba7684` |
| `tree_manifest_v1.json` | `crates/tierstore/tests/stored_formats/fixtures/tree_manifest_v1.json` | `e5ece36930f22ab106798ba275bfbb69a1d1fd6638f5ac652c792b76226237e3` |

The SHA-256 of a version 1 or version 2 list is its tree's id, the digest of
the key `cas/l/<id>` it is stored under; that of `tree_list_v2.bin` is also the
tree id in the header of `tree_list_l2.bin`, whose version 2 projection is
`tree_list_v2.bin` byte for byte. A `*_newer` fixture is its golden as a later
writer may write it (unknown JSON members; a minor version, set flags and
trailing bytes; a longer L2 header, ignored fields, an extension record), which
this package reads to the same tree.
