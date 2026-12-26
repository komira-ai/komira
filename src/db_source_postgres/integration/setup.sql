-- The tables of db_source_postgres_integration. The test runs this file in
-- the pinned server's single-user mode (`postgres --single -j`) before it
-- starts the server, so each statement ends with a semicolon and a blank
-- line. Every table is read both by komira's scan kinds and by the pinned
-- DuckDB's postgres extension (duckdb_answers.sql).

-- types: one column for every row of the Postgres type table of
-- docs/design/database_source.md. Row 1 ordinary values; row 2 the limits
-- and the special floats; row 3 a NULL in every column but id; row 4 the
-- empty values, negatives, a char(3) value shorter than 3, a date before
-- 1970; row 5 the far ends of the ranges both readers take.
CREATE TABLE public.types (
    id integer PRIMARY KEY,
    c_bool boolean,
    c_int2 smallint,
    c_int4 integer,
    c_int8 bigint,
    c_float4 real,
    c_float8 double precision,
    c_num_10_2 numeric(10, 2),
    c_num_38_5 numeric(38, 5),
    c_num_40_5 numeric(40, 5),
    c_num numeric,
    c_text text,
    c_varchar varchar(5),
    c_bpchar char(3),
    c_name name,
    c_bytea bytea,
    c_date date,
    c_time time,
    c_ts timestamp,
    c_tstz timestamptz
);

INSERT INTO public.types VALUES
    (1, true, 1, 2, 3, 1.5, 2.25, 12345678.90,
     1234567890123456789012345678.12345, 1.5, 12.375,
     'héllo', 'abcde', 'abc', 'nm', '\xdeadbeef'::bytea,
     '2020-02-29', '12:34:56.789012', '2020-02-29 12:34:56.789012',
     '2020-02-29 12:34:56.789012+00'),
    (2, false, -32768, -2147483648, -9223372036854775808, 'NaN', 'Infinity',
     -99999999.99, 999999999999999999999999999999999.99999,
     -12345678901234567890123456789012345.12345, 'NaN',
     'a	tab', 'x', 'é', 'n', '\x00ff'::bytea,
     '1970-01-01', '24:00:00', '1970-01-01 00:00:00',
     '1970-01-01 00:00:00+00'),
    (3, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL,
     NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL),
    (4, true, 32767, 2147483647, 9223372036854775807, '-Infinity', -0.5,
     -0.01, -0.00001, 0, 'Infinity',
     '', '', 'ab', '', ''::bytea,
     '1969-12-31', '00:00:00', '1969-12-31 23:59:59.999999',
     '1969-12-31 23:59:59.999999+00'),
    (5, false, 0, 0, 0, 3.4028235e38, 1.7976931348623157e308,
     0.01, 0.00001, 0.00001, '-Infinity',
     'line
feed', 'ab"c''', '  ', 'x', '\x0102030405060708090a0b0c0d0e0f10'::bytea,
     '4713-11-24 BC', '23:59:59.999999', '4713-11-24 00:00:00 BC',
     '294246-12-31 23:59:59.999999+00');

-- big: more than PG_PAGES_PER_SPLIT (1000) pages, so a table read is cut into
-- ctid ranges read under one exported snapshot. VACUUM ANALYZE sets the
-- relpages the reader plans from.
CREATE TABLE public.big (id bigint, pad text);

INSERT INTO public.big
SELECT g, repeat('p', 100) FROM generate_series(1, 120000) AS g;

VACUUM ANALYZE public.big;

-- One table per value komira refuses where DuckDB reads one: the date and
-- timestamp infinities, a NaN in a numeric read as DECIMAL, a timestamp past
-- the end of DuckDB's range.
CREATE TABLE public.date_infinity (c date);

INSERT INTO public.date_infinity VALUES ('infinity');

CREATE TABLE public.date_minus_infinity (c date);

INSERT INTO public.date_minus_infinity VALUES ('-infinity');

CREATE TABLE public.ts_infinity (c timestamp);

INSERT INTO public.ts_infinity VALUES ('infinity');

CREATE TABLE public.tstz_minus_infinity (c timestamptz);

INSERT INTO public.tstz_minus_infinity VALUES ('-infinity');

CREATE TABLE public.decimal_nan (c numeric(10, 2));

INSERT INTO public.decimal_nan VALUES ('NaN');

CREATE TABLE public.ts_past_duckdb (c timestamp);

INSERT INTO public.ts_past_duckdb VALUES ('294270-01-01 00:00:00');

-- One table per type the design refuses by name, each with one column `c`.
CREATE TYPE public.mood AS ENUM ('sad', 'happy');

CREATE TYPE public.pair AS (a integer, b integer);

CREATE TABLE public.refused_uuid (c uuid);

CREATE TABLE public.refused_json (c json);

CREATE TABLE public.refused_jsonb (c jsonb);

CREATE TABLE public.refused_interval (c interval);

CREATE TABLE public.refused_timetz (c timetz);

CREATE TABLE public.refused_money (c money);

CREATE TABLE public.refused_int4_array (c integer[]);

CREATE TABLE public.refused_text_array (c text[]);

CREATE TABLE public.refused_enum (c public.mood);

CREATE TABLE public.refused_composite (c public.pair);

CREATE TABLE public.refused_int4range (c int4range);

CREATE TABLE public.refused_inet (c inet);

CREATE TABLE public.refused_cidr (c cidr);

CREATE TABLE public.refused_macaddr (c macaddr);

CREATE TABLE public.refused_bit (c bit(3));

CREATE TABLE public.refused_varbit (c varbit);

CREATE TABLE public.refused_xml (c xml);

CREATE TABLE public.refused_tsvector (c tsvector);

CREATE TABLE public.refused_tsquery (c tsquery);

CREATE TABLE public.refused_oid (c oid);
