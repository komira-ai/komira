-- DuckDB's answers for db_source_postgres_integration: the pinned DuckDB
-- with its postgres extension, attached to the running server as `pg`
-- (the test's ATTACH, before this file), reading the tables setup.sql made.
-- Each answer is a tab-separated file in the directory DuckDB runs in, one
-- line per row, NULL written as the text NULL. A value is written in a form
-- the test makes from komira's Arrow value exactly: integers and DECIMALs
-- as DuckDB's text of them, floats as their text (the test parses it), text
-- and blobs as hex of their bytes, dates as days since 1970-01-01, times and
-- timestamps as microseconds.

-- The type DuckDB reads each column of `types` as.
COPY (
    SELECT column_name, column_type
    FROM (DESCRIBE SELECT * FROM pg.public.types)
) TO 'types.tsv' (FORMAT csv, DELIMITER '\t', HEADER false);

COPY (
    SELECT
        id,
        coalesce(c_bool::VARCHAR, 'NULL'),
        coalesce(c_int2::VARCHAR, 'NULL'),
        coalesce(c_int4::VARCHAR, 'NULL'),
        coalesce(c_int8::VARCHAR, 'NULL'),
        coalesce(c_float4::VARCHAR, 'NULL'),
        coalesce(c_float8::VARCHAR, 'NULL'),
        coalesce(c_num_10_2::VARCHAR, 'NULL'),
        coalesce(c_num_38_5::VARCHAR, 'NULL'),
        coalesce(c_num_40_5::VARCHAR, 'NULL'),
        coalesce(c_num::VARCHAR, 'NULL'),
        coalesce(hex(c_text), 'NULL'),
        coalesce(hex(c_varchar), 'NULL'),
        coalesce(hex(c_bpchar), 'NULL'),
        coalesce(hex(c_name), 'NULL'),
        coalesce(hex(c_bytea), 'NULL'),
        coalesce(date_diff('day', DATE '1970-01-01', c_date)::VARCHAR, 'NULL'),
        coalesce(epoch_us(DATE '1970-01-01' + c_time)::VARCHAR, 'NULL'),
        coalesce(epoch_us(c_ts)::VARCHAR, 'NULL'),
        coalesce(epoch_us(c_tstz)::VARCHAR, 'NULL')
    FROM pg.public.types
    ORDER BY id
) TO 'values.tsv' (FORMAT csv, DELIMITER '\t', HEADER false, QUOTE '');

-- The same query komira's query kind reads, through postgres_query: the
-- types of its result columns, then its rows.
COPY (
    SELECT column_name, column_type
    FROM (DESCRIBE SELECT * FROM postgres_query('pg', 'SELECT id, c_int4::bigint * 2 AS doubled, c_text || ''!'' AS shout, c_num_10_2 + 1 AS plus_one, length(c_bpchar) AS bpchar_length FROM public.types WHERE id <> 3 ORDER BY id'))
) TO 'query_types.tsv' (FORMAT csv, DELIMITER '\t', HEADER false);

COPY (
    SELECT
        id,
        coalesce(doubled::VARCHAR, 'NULL'),
        coalesce(hex(shout), 'NULL'),
        coalesce(plus_one::VARCHAR, 'NULL'),
        coalesce(bpchar_length::VARCHAR, 'NULL')
    FROM postgres_query('pg', 'SELECT id, c_int4::bigint * 2 AS doubled, c_text || ''!'' AS shout, c_num_10_2 + 1 AS plus_one, length(c_bpchar) AS bpchar_length FROM public.types WHERE id <> 3 ORDER BY id')
    ORDER BY id
) TO 'query_values.tsv' (FORMAT csv, DELIMITER '\t', HEADER false, QUOTE '');

-- The rows of `big`, which komira reads in ctid splits: how many, and the
-- sums of id and of the length of pad.
COPY (
    SELECT count(*), sum(id), sum(length(pad))
    FROM pg.public.big
) TO 'big.tsv' (FORMAT csv, DELIMITER '\t', HEADER false);

-- What DuckDB reads for each value komira refuses (komira's departures), by
-- table name.
COPY (
    SELECT * FROM (
    SELECT 'date_infinity', coalesce(c::VARCHAR, 'NULL') FROM pg.public.date_infinity
    UNION ALL
    SELECT 'date_minus_infinity', coalesce(c::VARCHAR, 'NULL') FROM pg.public.date_minus_infinity
    UNION ALL
    SELECT 'ts_infinity', coalesce(c::VARCHAR, 'NULL') FROM pg.public.ts_infinity
    UNION ALL
    SELECT 'tstz_minus_infinity', coalesce(c::VARCHAR, 'NULL') FROM pg.public.tstz_minus_infinity
    UNION ALL
    SELECT 'decimal_nan', coalesce(c::VARCHAR, 'NULL') FROM pg.public.decimal_nan
    UNION ALL
    SELECT 'ts_past_duckdb', coalesce(c::VARCHAR, 'NULL') FROM pg.public.ts_past_duckdb
    ) ORDER BY 1
) TO 'departures.tsv' (FORMAT csv, DELIMITER '\t', HEADER false, QUOTE '');

-- The type DuckDB reads each column komira refuses as (a parity gap of
-- komira's until it has the type), by the name of the refused_ table.
COPY (
    SELECT * FROM (
    SELECT 'bit', column_type FROM (DESCRIBE pg.public.refused_bit)
    UNION ALL
    SELECT 'cidr', column_type FROM (DESCRIBE pg.public.refused_cidr)
    UNION ALL
    SELECT 'composite', column_type FROM (DESCRIBE pg.public.refused_composite)
    UNION ALL
    SELECT 'enum', column_type FROM (DESCRIBE pg.public.refused_enum)
    UNION ALL
    SELECT 'inet', column_type FROM (DESCRIBE pg.public.refused_inet)
    UNION ALL
    SELECT 'int4_array', column_type FROM (DESCRIBE pg.public.refused_int4_array)
    UNION ALL
    SELECT 'int4range', column_type FROM (DESCRIBE pg.public.refused_int4range)
    UNION ALL
    SELECT 'interval', column_type FROM (DESCRIBE pg.public.refused_interval)
    UNION ALL
    SELECT 'json', column_type FROM (DESCRIBE pg.public.refused_json)
    UNION ALL
    SELECT 'jsonb', column_type FROM (DESCRIBE pg.public.refused_jsonb)
    UNION ALL
    SELECT 'macaddr', column_type FROM (DESCRIBE pg.public.refused_macaddr)
    UNION ALL
    SELECT 'money', column_type FROM (DESCRIBE pg.public.refused_money)
    UNION ALL
    SELECT 'oid', column_type FROM (DESCRIBE pg.public.refused_oid)
    UNION ALL
    SELECT 'text_array', column_type FROM (DESCRIBE pg.public.refused_text_array)
    UNION ALL
    SELECT 'timetz', column_type FROM (DESCRIBE pg.public.refused_timetz)
    UNION ALL
    SELECT 'tsquery', column_type FROM (DESCRIBE pg.public.refused_tsquery)
    UNION ALL
    SELECT 'tsvector', column_type FROM (DESCRIBE pg.public.refused_tsvector)
    UNION ALL
    SELECT 'uuid', column_type FROM (DESCRIBE pg.public.refused_uuid)
    UNION ALL
    SELECT 'varbit', column_type FROM (DESCRIBE pg.public.refused_varbit)
    UNION ALL
    SELECT 'xml', column_type FROM (DESCRIBE pg.public.refused_xml)
    ) ORDER BY 1
) TO 'refused_types.tsv' (FORMAT csv, DELIMITER '\t', HEADER false, QUOTE '');
