-- The cases of the SQLite scan conformance. DuckDB (with its sqlite_scanner
-- extension, loaded by the oracle) reads the table `t` of types.db with
-- sqlite_scan and writes each answer to <case>.tsv; tests/test_sqlite_scan_parity
-- reads the same table through db_source_sqlite and compares.
--   types   DuckDB's type of every column (DESCRIBE), by column name.
--   values  every value but the BLOB columns', ordered by id: DuckDB writes
--           each as text.
--   blobs   the two BLOB columns (c_blob, and c_untyped, which has no declared
--           type) as lower-case hex, ordered by id.
-- c_boolean is read through CAST(... AS BOOLEAN) in `types` and `values`:
-- komira reads a column declared BOOLEAN as BOOLEAN (SQLite stores a boolean
-- as the integer 0 or 1), as Spark's SQLite JDBC reader and polars do, while
-- DuckDB's sqlite_scanner gives it no boolean type. DuckDB is the oracle for
-- the values of the column; the cast makes both sides compare BOOLEANs.
-- One query per line, ending in `TO '<case>.tsv' (...);`.
COPY (SELECT column_name, column_type FROM (DESCRIBE SELECT * REPLACE (CAST(c_boolean AS BOOLEAN) AS c_boolean) FROM sqlite_scan('types.db', 't'))) TO 'types.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
COPY (SELECT id, c_integer, c_int, c_bigint, c_tinyint, c_varchar, c_character, c_nchar, c_clob, c_text, c_real, c_float, c_double, c_double_precision, c_decimal, c_numeric, c_floating_point, c_date, c_datetime, c_timestamp, c_time, CAST(c_boolean AS BOOLEAN) AS c_boolean, c_json FROM sqlite_scan('types.db', 't') ORDER BY id) TO 'values.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
COPY (SELECT id, lower(hex(c_blob)) AS c_blob, lower(hex(c_untyped)) AS c_untyped FROM sqlite_scan('types.db', 't') ORDER BY id) TO 'blobs.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
