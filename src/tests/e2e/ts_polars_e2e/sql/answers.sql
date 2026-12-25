-- Each frame program of node/tests/frame_programs.ts written in SQL over the
-- trips table (trips.sql), its answer written as <program>.tsv as the SQL
-- conformance corpus writes an answer of `order: rows`: DuckDB's CSV writer,
-- TAB between cells, a header line, the rows sorted by the text of each
-- column in turn, NULLs first (node/tests/conformance/render.ts writes a
-- frame's Table the same way).
--
-- What polars answers where SQL answers otherwise is spelled out: a sum of
-- no values is 0 (coalesce); n_unique counts a NULL as one more value; `rem`
-- has the sign of the divisor; nodejs-polars' `div` of two integers is the
-- quotient truncated toward zero; and each result has polars' type where it
-- is not DuckDB's (an Int32 sum, a Float32 mean, an Int32 literal). A cast of
-- a float to an integer truncates it toward zero, as polars casts. polars'
-- sort puts a key's NULLs first unless nullsLast, descending or not.
--
-- A program whose rows come in an order it sets (`order: "query"`) is written
-- in that order, its ORDER BY the program's sort; head(n) is LIMIT n.
--
-- trips_csv and trips_ndjson are the trips table's committed copies, read
-- with the column types the engine infers from their text (BIGINT, VARCHAR,
-- DOUBLE, BOOLEAN); the CSV copy's fields are separated by `;`, and its two
-- zones the Parquet table leaves NULL are `centre`.

CREATE TABLE trips_csv AS FROM read_csv('trips.csv', delim = ';', header = true, auto_detect = false,
    columns = {'id': 'BIGINT', 'zone': 'VARCHAR', 'fare': 'DOUBLE', 'passengers': 'BIGINT', 'tip': 'DOUBLE', 'paid': 'BOOLEAN'});

CREATE TABLE trips_ndjson AS FROM read_json('trips.ndjson', format = 'newline_delimited',
    columns = {'id': 'BIGINT', 'zone': 'VARCHAR', 'fare': 'DOUBLE', 'passengers': 'BIGINT', 'tip': 'DOUBLE', 'paid': 'BOOLEAN'});

COPY (FROM (
    SELECT coalesce(sum(fare), 0) AS fare,
           count(id) AS "rows",
           CAST(avg(tip) AS FLOAT) AS mean_tip,
           max(passengers) AS most,
           count(DISTINCT zone) + CASE WHEN count(*) > count(zone) THEN 1 ELSE 0 END AS zones
    FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'aggregate_select.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id,
           fare * 2 AS "double",
           passengers + 1 AS more,
           fare - tip AS net,
           fare / 4 AS quarter,
           passengers * passengers AS squared,
           tip + CAST(1 AS FLOAT) AS tip_more
    FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'arithmetic.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id,
           CAST(trunc(fare) AS BIGINT) AS fare_int,
           CAST(passengers AS DOUBLE) AS p_float,
           CAST(tip AS DOUBLE) AS tip_wide,
           CAST(id AS INTEGER) AS id_int32,
           CAST(passengers AS VARCHAR) AS p_text,
           fare AS "same"
    FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'cast.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id,
           fare = 10 AS eq,
           fare <> 10 AS neq,
           passengers > 2 AS gt,
           passengers >= id AS gt_eq,
           tip < 1 AS lt,
           zone <= 'north' AS lt_eq
    FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'compare.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT zone, coalesce(sum(fare), 0) AS fare FROM trips WHERE fare > 10 GROUP BY zone
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'design_example.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT * FROM trips WHERE (fare > 10 AND zone IS NOT NULL) OR NOT paid
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'filter.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT * FROM trips WHERE paid
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'filter_column.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT zone,
           min(fare) AS least,
           max(fare) AS most,
           avg(fare) AS mean,
           CAST(coalesce(sum(passengers), 0) AS INTEGER) AS passengers,
           count(tip) AS tips,
           count(DISTINCT passengers) + CASE WHEN count(*) > count(passengers) THEN 1 ELSE 0 END AS sizes,
           coalesce(sum(CAST(paid AS BIGINT)), 0) AS paid
    FROM trips GROUP BY zone
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'group_by_agg.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT zone, paid, count(*) AS len FROM trips GROUP BY zone, paid
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'group_by_len.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT zone, median(fare) AS median, stddev_samp(fare) AS std, CAST(var_samp(tip) AS FLOAT) AS var FROM trips GROUP BY zone
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'group_by_statistics.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT * FROM trips ORDER BY id LIMIT 3
) TO 'head.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT * FROM trips ORDER BY id LIMIT 5
) TO 'head_default.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT * FROM trips ORDER BY id LIMIT 100
) TO 'head_past_end.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT * FROM (SELECT * FROM trips ORDER BY id DESC LIMIT 6) WHERE paid ORDER BY id DESC
) TO 'head_then_filter.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT * FROM trips ORDER BY id LIMIT 0
) TO 'head_zero.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id,
           CAST(trunc(id / passengers) AS BIGINT) AS per,
           CAST(trunc(passengers / 2) AS INTEGER) AS half
    FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'integer_division.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT * FROM trips ORDER BY fare DESC NULLS LAST LIMIT 4
) TO 'limit.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id,
           ((id % 3) + 3) % 3 AS by_three,
           CAST(((passengers % -2) + -2) % -2 AS INTEGER) AS by_minus_two,
           ((id % passengers) + passengers) % passengers AS by_passengers
    FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'modulo.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id, zone IS NULL AS no_zone, fare IS NOT NULL AS has_fare FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'nulls.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT * FROM trips_csv
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'scan_csv.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT id, zone, fare FROM trips_csv WHERE fare > 10 ORDER BY id
) TO 'scan_csv_sorted.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT * FROM trips_ndjson
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'scan_ndjson.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT * FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'scan_parquet.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT zone, fare AS price, id FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'select.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id, CAST(1 AS INTEGER) AS one, CAST(2.5 AS DOUBLE) AS half FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'select_literal.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT * FROM trips ORDER BY fare ASC NULLS FIRST, id ASC NULLS FIRST
) TO 'sort.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT * FROM trips ORDER BY fare DESC NULLS FIRST, id DESC NULLS FIRST
) TO 'sort_descending.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT * FROM trips ORDER BY fare ASC NULLS LAST, id ASC NULLS LAST
) TO 'sort_nulls_last.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT * FROM trips ORDER BY zone ASC NULLS LAST, fare DESC NULLS LAST, id ASC NULLS FIRST
) TO 'sort_per_key.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT zone, count(*) AS len FROM trips GROUP BY zone
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'sort_then_group_by.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT id, passengers, fare AS price FROM trips WHERE fare IS NOT NULL
    ORDER BY passengers DESC NULLS LAST, id DESC NULLS LAST
) TO 'sort_then_select.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT id, zone, fare + 1 AS fare, passengers, tip, paid FROM trips ORDER BY id
) TO 'sort_then_with_columns.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id, zone, fare,
           CAST(passengers + 1 AS INTEGER) AS passengers,
           tip, paid,
           fare * 2 AS "double",
           CAST(1 AS INTEGER) AS one
    FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'with_columns.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
