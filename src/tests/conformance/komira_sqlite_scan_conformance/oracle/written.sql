-- The table the pinned DuckDB writes into a SQLite file through its `sqlite`
-- extension (ATTACH ... TYPE sqlite, then CREATE TABLE ... AS), for each type
-- komira's SQLite writer holds. runner/written.mojo writes the same four rows
-- through SqliteTableWriter; tests/test_sqlite_types_match_duckdb.mojo
-- compares the two files column by column: the declared type and, for every
-- row, the storage class and value.
--   row 1  ordinary values        row 3  limits and negatives, empty text
--   row 2  NULL in every column   row 4  zeros, a line feed, quotes, non-ASCII
-- The first statement makes the output directory `duck`: DuckDB creates it
-- only by writing a partitioned COPY, and the ATTACH below needs it to exist.
COPY (SELECT 1 AS k, 1 AS v) TO 'duck' (FORMAT csv, PARTITION_BY (k));
ATTACH 'duck/duck.db' AS s (TYPE sqlite);
CREATE TABLE s.t AS SELECT * FROM (VALUES
 (1, true, 1::TINYINT, 2::SMALLINT, 3::INTEGER, 4::BIGINT, 5::UTINYINT, 6::USMALLINT, 7::UINTEGER, 0.1::FLOAT, 2.5::DOUBLE, (-1.50)::DECIMAL(9,2), 'x'::VARCHAR, 'ab'::BLOB, DATE '2026-09-02', TIME '12:34:56.5', TIMESTAMP '2026-09-02 01:02:03.25', TIMESTAMPTZ '2026-09-02 01:02:03.5+00', 'NaN'::DOUBLE, 'inf'::DOUBLE, '-inf'::DOUBLE, 12345678901234567890.1234567890::DECIMAL(38,10), 42::DECIMAL(18,0), TIMESTAMP_S '2026-09-02 01:02:03', TIMESTAMP_MS '2026-09-02 01:02:03.123', TIMESTAMP_NS '2026-09-02 01:02:03.123456789'),
 (2, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL),
 (3, false, (-128)::TINYINT, (-32768)::SMALLINT, (-2147483648)::INTEGER, '-9223372036854775808'::BIGINT, 255::UTINYINT, 65535::USMALLINT, 4294967295::UINTEGER, 1e30::FLOAT, (-0.0)::DOUBLE, 0.00::DECIMAL(9,2), ''::VARCHAR, ''::BLOB, DATE '1969-12-31', TIME '00:00:00', TIMESTAMP '1969-12-31 23:59:59.999999', TIMESTAMPTZ '0001-01-01 00:00:00+00', 1.5::DOUBLE, 1.5::DOUBLE, 1.5::DOUBLE, (-0.0000000001)::DECIMAL(38,10), (-7)::DECIMAL(18,0), TIMESTAMP_S '1969-12-31 23:59:59', TIMESTAMP_MS '1969-12-31 23:59:59.999', TIMESTAMP_NS '1969-12-31 23:59:59.999999999'),
 (4, true, 0::TINYINT, 0::SMALLINT, 0::INTEGER, 0::BIGINT, 0::UTINYINT, 0::USMALLINT, 0::UINTEGER, 16777216::FLOAT, 1e300::DOUBLE, 9999999.99::DECIMAL(9,2), E'a\n"b'' é'::VARCHAR, '\x00\xff'::BLOB, DATE '0001-01-01', TIME '23:59:59.999999', TIMESTAMP '0001-01-01 00:00:00', TIMESTAMPTZ '2026-09-02 01:02:03+00', 0.5::DOUBLE, 0.5::DOUBLE, 0.5::DOUBLE, 0::DECIMAL(38,10), 0::DECIMAL(18,0), TIMESTAMP_S '1970-01-01 00:00:00', TIMESTAMP_MS '1970-01-01 00:00:00.001', TIMESTAMP_NS '1970-01-01 00:00:00.000000001')
) v(id, c_boolean, c_tinyint, c_smallint, c_integer, c_bigint, c_utinyint, c_usmallint, c_uinteger, c_float, c_double, c_decimal, c_varchar, c_blob, c_date, c_time, c_timestamp, c_timestamptz, c_double_nan, c_double_inf, c_double_ninf, c_decimal_big, c_decimal0, c_timestamp_s, c_timestamp_ms, c_timestamp_ns);
DETACH s;
COPY (SELECT 1 AS done) TO 'done.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
