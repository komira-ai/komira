"""The benchmark corpus's stored plans run by the stored-plan arm, held to
DuckDB's answers: a test-only library with no code of its own, so that its
tests may take the plans, the data and the answers from the build target that
makes them (`//src/sql_shell:bench_plans`), which is built from `bench_plans`
and `bench_runner`. `tests/test_stored_plan_answers.mojo` says what it holds."""
