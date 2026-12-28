"""`komira_engine_linked_conformance`: SQL answers of the published libkomira,
held to the pinned DuckDB's.

Test-only; nothing depends on it. The module has no code of its own: each file
of tests/ is a whole program that binds SQL text in its own process, runs the
plan bytes through libkomira (`komira_so_door`) and imports no engine code.
"""
