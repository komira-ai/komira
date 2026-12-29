"""`komira_engine_linked_conformance`: what the published libkomira answers,
writes, refuses and cancels, sent as plan bytes.

Test-only; nothing depends on it. The module has no code of its own: each file
of tests/ is a whole program that builds its plans in its own process, from SQL
text or from plan nodes, runs their bytes through libkomira (`komira_so_door`,
`komira_sql_door`) and imports no engine code. The answers are DuckDB's where a
file's header says so, and else computed from the rows the test wrote.
"""
