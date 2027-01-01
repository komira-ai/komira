"""`copy_readback`: the checks of the pinned DuckDB reading back the Parquet,
CSV and JSON files a COPY run through the shell and libkomira writes
(`:copy_komira`, `:copy_readback_oracle` in src/sql_shell/BUCK).

Test-only; nothing depends on it. It is a library of its own, not part of
`sql_shell`, because its checks are no part of the shell: they only read
the files the build actions wrote.
`checks.mojo` reads the files the build actions wrote.
"""
