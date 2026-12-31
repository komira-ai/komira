-- DuckDB's answers for db_source_mysql_integration: the pinned DuckDB with
-- its mysql extension, attached to the running server as `my` (the test's
-- ATTACH, before this file), reading the tables setup.sql made. Each answer
-- is a tab-separated file in the directory DuckDB runs in, one line per row,
-- NULL written as the text NULL. A value is written in a form the test makes
-- from komira's Arrow value exactly: integers and DECIMALs as DuckDB's text
-- of them, floats as their text (the test parses it), text and blobs as hex
-- of their bytes, dates as days since 1970-01-01, timestamps as
-- microseconds.

-- The type DuckDB reads each column of `types` as.
COPY (
    SELECT column_name, column_type
    FROM (DESCRIBE SELECT * FROM my.komira.types)
) TO 'types.tsv' (FORMAT csv, DELIMITER '\t', HEADER false);

COPY (
    SELECT
        id,
        coalesce(c_bool::VARCHAR, 'NULL'),
        coalesce(c_bit1::VARCHAR, 'NULL'),
        coalesce(c_int8::VARCHAR, 'NULL'),
        coalesce(c_int16::VARCHAR, 'NULL'),
        coalesce(c_int24::VARCHAR, 'NULL'),
        coalesce(c_int32::VARCHAR, 'NULL'),
        coalesce(c_int64::VARCHAR, 'NULL'),
        coalesce(c_uint8::VARCHAR, 'NULL'),
        coalesce(c_uint16::VARCHAR, 'NULL'),
        coalesce(c_uint24::VARCHAR, 'NULL'),
        coalesce(c_uint32::VARCHAR, 'NULL'),
        coalesce(c_uint64::VARCHAR, 'NULL'),
        coalesce(c_float::VARCHAR, 'NULL'),
        coalesce(c_double::VARCHAR, 'NULL'),
        coalesce(c_dec_10_2::VARCHAR, 'NULL'),
        coalesce(c_dec_38_5::VARCHAR, 'NULL'),
        coalesce(hex(c_char), 'NULL'),
        coalesce(hex(c_varchar), 'NULL'),
        coalesce(hex(c_tinytext), 'NULL'),
        coalesce(hex(c_text), 'NULL'),
        coalesce(hex(c_mediumtext), 'NULL'),
        coalesce(hex(c_longtext), 'NULL'),
        coalesce(hex(c_binary), 'NULL'),
        coalesce(hex(c_varbinary), 'NULL'),
        coalesce(hex(c_tinyblob), 'NULL'),
        coalesce(hex(c_blob), 'NULL'),
        coalesce(hex(c_mediumblob), 'NULL'),
        coalesce(hex(c_longblob), 'NULL'),
        coalesce(date_diff('day', DATE '1970-01-01', c_date)::VARCHAR, 'NULL'),
        coalesce(epoch_us(c_datetime)::VARCHAR, 'NULL'),
        coalesce(epoch_us(c_timestamp)::VARCHAR, 'NULL'),
        coalesce(c_year::VARCHAR, 'NULL')
    FROM my.komira.types
    ORDER BY id
) TO 'values.tsv' (FORMAT csv, DELIMITER '\t', HEADER false, QUOTE '');

-- The same query komira's query kind reads, through mysql_query: the types
-- of its result columns, then its rows.
COPY (
    SELECT column_name, column_type
    FROM (DESCRIBE SELECT * FROM mysql_query('my', 'SELECT id, c_int32 * 2 AS doubled, CONCAT(c_varchar, ''!'') AS shout, c_dec_10_2 + 1 AS plus_one, c_double / 2 AS half, c_date AS day, c_datetime AS stamp FROM types WHERE id <> 3 ORDER BY id'))
) TO 'query_types.tsv' (FORMAT csv, DELIMITER '\t', HEADER false);

COPY (
    SELECT
        id,
        coalesce(doubled::VARCHAR, 'NULL'),
        coalesce(hex(shout), 'NULL'),
        coalesce(plus_one::VARCHAR, 'NULL'),
        coalesce(half::VARCHAR, 'NULL'),
        coalesce(date_diff('day', DATE '1970-01-01', day)::VARCHAR, 'NULL'),
        coalesce(epoch_us(stamp)::VARCHAR, 'NULL')
    FROM mysql_query('my', 'SELECT id, c_int32 * 2 AS doubled, CONCAT(c_varchar, ''!'') AS shout, c_dec_10_2 + 1 AS plus_one, c_double / 2 AS half, c_date AS day, c_datetime AS stamp FROM types WHERE id <> 3 ORDER BY id')
    ORDER BY id
) TO 'query_values.tsv' (FORMAT csv, DELIMITER '\t', HEADER false, QUOTE '');

-- The view komira reads like a table: the types of its columns, then its
-- rows.
COPY (
    SELECT column_name, column_type
    FROM (DESCRIBE SELECT * FROM my.komira.types_view)
) TO 'view_types.tsv' (FORMAT csv, DELIMITER '\t', HEADER false);

COPY (
    SELECT
        id,
        coalesce(c_int32::VARCHAR, 'NULL'),
        coalesce(hex(c_varchar), 'NULL')
    FROM my.komira.types_view
    ORDER BY id
) TO 'view_values.tsv' (FORMAT csv, DELIMITER '\t', HEADER false, QUOTE '');

-- The ids each pushed filter keeps, one line per filter, in the order the
-- test lists them: komira's table read with the same filter pushed into its
-- SELECT must keep the same rows. DuckDB filters these rows itself, its own
-- pushdown off: it writes a backslash into a MySQL string literal unescaped,
-- which the server's default sql_mode reads as an escape.
SET mysql_experimental_filter_pushdown = false;

COPY (
    SELECT 'int32_ge', coalesce(string_agg(id::VARCHAR, ',' ORDER BY id), '') FROM my.komira.types WHERE c_int32 >= 4
    UNION ALL
    SELECT 'uint32_eq', coalesce(string_agg(id::VARCHAR, ',' ORDER BY id), '') FROM my.komira.types WHERE c_uint32 = 4294967295
    UNION ALL
    SELECT 'decimal_lt', coalesce(string_agg(id::VARCHAR, ',' ORDER BY id), '') FROM my.komira.types WHERE c_dec_10_2 < 0
    UNION ALL
    SELECT 'bool_eq', coalesce(string_agg(id::VARCHAR, ',' ORDER BY id), '') FROM my.komira.types WHERE c_bool = true
    UNION ALL
    SELECT 'date_gt', coalesce(string_agg(id::VARCHAR, ',' ORDER BY id), '') FROM my.komira.types WHERE c_date > DATE '1970-01-01'
    UNION ALL
    SELECT 'datetime_le', coalesce(string_agg(id::VARCHAR, ',' ORDER BY id), '') FROM my.komira.types WHERE c_datetime <= TIMESTAMP '1969-12-31 23:59:59.999999'
    UNION ALL
    SELECT 'text_in', coalesce(string_agg(id::VARCHAR, ',' ORDER BY id), '') FROM my.komira.types WHERE c_text IN ('text', 'y', '\')
    UNION ALL
    SELECT 'varchar_eq_quote', coalesce(string_agg(id::VARCHAR, ',' ORDER BY id), '') FROM my.komira.types WHERE c_varchar = 'ab"c'''
    UNION ALL
    SELECT 'year_ne', coalesce(string_agg(id::VARCHAR, ',' ORDER BY id), '') FROM my.komira.types WHERE c_year <> 2020
) TO 'pushed.tsv' (FORMAT csv, DELIMITER '\t', HEADER false, QUOTE '');

-- What DuckDB reads for each value komira refuses (komira's departures), by
-- table name.
SET mysql_incomplete_dates_as_nulls = false;

COPY (
    SELECT * FROM (
    SELECT 'bool_two', coalesce(c::VARCHAR, 'NULL') FROM my.komira.bool_two
    UNION ALL
    SELECT 'zero_date', coalesce(c::VARCHAR, 'NULL') FROM my.komira.zero_date
    UNION ALL
    SELECT 'zero_datetime', coalesce(c::VARCHAR, 'NULL') FROM my.komira.zero_datetime
    UNION ALL
    SELECT 'zero_timestamp', coalesce(c::VARCHAR, 'NULL') FROM my.komira.zero_timestamp
    ) ORDER BY 1
) TO 'departures.tsv' (FORMAT csv, DELIMITER '\t', HEADER false, QUOTE '');

-- The type DuckDB reads each column komira refuses as (a parity gap of
-- komira's until it has the type), by the name of the refused_ table.
COPY (
    SELECT * FROM (
    SELECT 'bit8', column_type FROM (DESCRIBE my.komira.refused_bit8)
    UNION ALL
    SELECT 'decimal_65', column_type FROM (DESCRIBE my.komira.refused_decimal_65)
    UNION ALL
    SELECT 'enum', column_type FROM (DESCRIBE my.komira.refused_enum)
    UNION ALL
    SELECT 'geometry', column_type FROM (DESCRIBE my.komira.refused_geometry)
    UNION ALL
    SELECT 'json', column_type FROM (DESCRIBE my.komira.refused_json)
    UNION ALL
    SELECT 'point', column_type FROM (DESCRIBE my.komira.refused_point)
    UNION ALL
    SELECT 'set', column_type FROM (DESCRIBE my.komira.refused_set)
    UNION ALL
    SELECT 'time', column_type FROM (DESCRIBE my.komira.refused_time)
    ) ORDER BY 1
) TO 'refused_types.tsv' (FORMAT csv, DELIMITER '\t', HEADER false, QUOTE '');

-- The rows DuckDB reads from the MyISAM table komira refuses for its engine.
COPY (
    SELECT id FROM my.komira.engine_myisam
) TO 'myisam.tsv' (FORMAT csv, DELIMITER '\t', HEADER false, QUOTE '');
