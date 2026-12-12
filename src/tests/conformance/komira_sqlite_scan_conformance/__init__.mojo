"""`komira_sqlite_scan_conformance`: komira's SQLite table reader, held to the
answers of the pinned DuckDB's `sqlite_scanner` extension.

Test-only; nothing depends on it. The database `types.db` is written by a
program of this package (BUCK: `:types_database`), oracle/cases.sql runs
`sqlite_scan` over it in the pinned DuckDB with the extension loaded, and
tests/ reads the same table through db_source_sqlite and compares each
column's type and each value. The module has no code of its own.
"""
