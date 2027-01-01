"""`function_coverage_linked`: the function coverage table measured through the
published libkomira, loaded when the test runs (`komira_sql_door`). Test-only;
it links no executor. The cases the plan codec refuses are selected here by
running the codec (plan_wire) in the test's process and held to
codec_refused.tsv; their outcomes are credited from that file, which sql_shell's
test_run_sql_codec_refused holds to `run_sql`."""
