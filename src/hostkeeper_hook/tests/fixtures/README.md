# hostkeeper_hook test fixtures

Records the Rust crate `js-update-hook` wrote (serde_json's pretty form plus a
final newline). `test_state_record_files` copies each into a state folder and holds
that it loads as the record it names, and that the Mojo save of that record
writes the file's bytes exactly.

| file | origin: komira-ai/jobscheduler, `crates/js-update-hook/tests/state_record.rs` | SHA-256 |
|---|---|---|
| `note_b.json` | line 75, the bytes asserted after `held.save(&Note::new("b"))` in `a_second_save_replaces_the_first_whole` | `b6481367a16fbf070b8403b19a0e5625088f1d0000e22050a267d16c0f219416` |
| `note_first.json` | line 58, the bytes asserted after `held.save(&Note::new("first"))` in `a_saved_record_loads_back_and_leaves_no_temporary_file` | `4e678751de8958b8966d0f43f9888be6164e13daa94780a4851ed7b7d5fd7ca2` |
| `note_kept.json` | line 569, the bytes asserted after `held.save(&Note::new("kept"))` in `a_state_directory_swapped_for_a_link_after_the_open_redirects_nothing` | `e391904f73cbaad83c302a18567f377161cd8c9f9233bd36ceee03d8ea235a50` |
