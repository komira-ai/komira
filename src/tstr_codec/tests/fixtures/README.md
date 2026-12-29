# Test fixtures

Copies of tierstore's version 1 tree-record fixtures, byte for byte. komira
never reads the tierstore repository at build time; these copies are what
`tests/test_build_fixture_tree.mojo` reads.

| File | Origin in komira-ai/tierstore | SHA-256 |
|---|---|---|
| `tree_record_v1_child.bin` | `crates/tierstore/tests/stored_formats/fixtures/tree_record_v1_child.bin` | `2713448e8faaa0c012486a0b2546a74aabff7052a8d1b2cc71e423e574c0100a` |
| `tree_record_v1_root.bin` | `crates/tierstore/tests/stored_formats/fixtures/tree_record_v1_root.bin` | `704da45d28e77b0205d40810455f478caa92ca0b7d31271b49c0794ae901d899` |

A record's digest is the SHA-256 of its bytes, so each SHA-256 above is also
the digest of the record the file holds; the root's is the digest of the
tree. The test checks both.
