"""The SQL tests that run through the published libkomira: a test-only library
with no code of its own. Each test binds its SQL text in its own process
(komira_sql_door's `SqlDoor`: the SQL library and the Parquet footers) and
runs the plan bytes through libkomira's `komira_plan_stream`, so it compiles
none of the engine. The tests are in `tests/`, each file's header says what it
covers, and `:sql_linked_tests` in src/sql_shell/BUCK holds their data."""
