"""The `test_run_sql_*` tests, which drive the engine's SQL door (sdk_exec's
`run_sql`) from SQL text and hold it to DuckDB's answers or to answers the
test computes: a test-only library with no code of its own. It is not part of
`sql_shell` because these tests never open libkomira, and `sql_shell`'s runs
get libkomira's directory (`lib_dirs`), which a target that links the engine
may not have. The tests are in `tests/`, each file's header says what it
covers, and `:run_sql_tests` in src/sql_shell/BUCK holds their data."""
