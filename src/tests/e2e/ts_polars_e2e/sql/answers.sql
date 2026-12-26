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

-- The joins: polars' columns in polars' order. An inner and a left join keep
-- the left key only, a full join both keys (the right one `id_right`) unless
-- it coalesces them, a right join the left columns but the key then the right
-- ones, a semi and an anti join the left columns; a right column whose name
-- the left has takes the suffix.

COPY (FROM (
    SELECT l.id, l.zone, l.fare, r.passengers, r.zone AS zone_right
    FROM (SELECT id, zone, fare FROM trips) l
    JOIN (SELECT id, passengers, zone FROM trips WHERE passengers > 2) r ON l.id = r.id
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'join_inner.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT l.id, l.fare, r.tip FROM trips l JOIN trips r ON l.id = r.id
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'join_inner_keys.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT l.id, l.fare, r.tip FROM trips l LEFT JOIN (SELECT id, tip FROM trips WHERE paid) r ON l.id = r.id
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'join_left.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT l.zone, r.id, r.fare FROM (SELECT id, zone FROM trips WHERE id < 6) l RIGHT JOIN trips r ON l.id = r.id
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'join_right.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT l.id, l.zone, r.id AS id_right, r.fare
    FROM (SELECT id, zone FROM trips WHERE id < 8) l FULL JOIN (SELECT id, fare FROM trips WHERE id > 4) r ON l.id = r.id
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'join_full.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT coalesce(l.id, r.id) AS id, l.zone, r.fare
    FROM (SELECT id, zone FROM trips WHERE id < 8) l FULL JOIN (SELECT id, fare FROM trips WHERE id > 4) r ON l.id = r.id
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'join_full_coalesce.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT * FROM trips WHERE id IN (SELECT id FROM trips WHERE paid)
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'join_semi.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT * FROM trips WHERE id NOT IN (SELECT id FROM trips WHERE paid)
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'join_anti.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT l.id, r.id AS id_other, r.zone FROM (SELECT id FROM trips WHERE id < 4) l CROSS JOIN (SELECT id, zone FROM trips WHERE id > 10) r
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'join_cross.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

-- The windows. An aggregate over a partition (the whole frame without one)
-- is the window of the partition, a sum of no values 0 as polars sums; a
-- rank orders the values with their NULLs last and is NULL where the value
-- is: "max" is the count of values less the rank the other way plus 1, and
-- "average" the mean of "min" and "max". The running, rolling, shifting and
-- filling windows read the rows in the frame's sort (by id), or in the
-- over's orderBy: a running value is NULL where the value is, a running
-- count never; a rolling value is NULL where fewer of its rows than the
-- minimum are not NULL; a forward fill is the last value that is not NULL up
-- to the row and a backward fill the first from it on; an interpolation is
-- the line between the values before and after, by row position, NULL
-- before the first value and after the last.

COPY (FROM (
    SELECT id, fare, coalesce(sum(fare) OVER (), 0) AS total, count(passengers) OVER () AS n FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'window_broadcast.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT *,
           CASE WHEN fare IS NULL THEN NULL
                ELSE sum(fare) OVER (PARTITION BY zone ORDER BY id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) END AS zone_run
    FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'window_cum_over.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT *,
           CASE WHEN fare IS NULL THEN NULL ELSE sum(fare) OVER running END AS run_fare,
           count(passengers) OVER running AS run_n,
           CASE WHEN passengers IS NULL THEN NULL ELSE min(passengers) OVER running END AS low,
           CASE WHEN passengers IS NULL THEN NULL
                ELSE max(passengers) OVER (ORDER BY id DESC ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) END AS high_back
    FROM trips
    WINDOW running AS (ORDER BY id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
    ORDER BY id
) TO 'window_cumulative.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT id, fare,
           last_value(fare IGNORE NULLS) OVER (ORDER BY id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS ffill,
           first_value(fare IGNORE NULLS) OVER (ORDER BY id ROWS BETWEEN CURRENT ROW AND UNBOUNDED FOLLOWING) AS bfill,
           CASE WHEN fare IS NOT NULL THEN fare
                WHEN prev_pos IS NULL OR next_pos IS NULL THEN NULL
                ELSE prev_fare + (next_fare - prev_fare) * (pos - prev_pos) / (next_pos - prev_pos) END AS line
    FROM (
        SELECT *,
               max(CASE WHEN fare IS NOT NULL THEN pos END) OVER (ORDER BY id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS prev_pos,
               last_value(fare IGNORE NULLS) OVER (ORDER BY id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS prev_fare,
               min(CASE WHEN fare IS NOT NULL THEN pos END) OVER (ORDER BY id ROWS BETWEEN CURRENT ROW AND UNBOUNDED FOLLOWING) AS next_pos,
               first_value(fare IGNORE NULLS) OVER (ORDER BY id ROWS BETWEEN CURRENT ROW AND UNBOUNDED FOLLOWING) AS next_fare
        FROM (SELECT *, row_number() OVER (ORDER BY id) AS pos FROM trips)
    )
    ORDER BY id
) TO 'window_fill.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT * FROM trips WHERE fare > (SELECT avg(fare) FROM trips)
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'window_filter.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT *,
           coalesce(sum(fare) OVER (PARTITION BY zone), 0) AS zone_fare,
           avg(passengers) OVER (PARTITION BY zone) AS zone_mean,
           max(passengers) OVER (PARTITION BY zone, paid) AS most
    FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'window_over.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id,
           CASE WHEN passengers IS NULL THEN NULL ELSE r_min END AS r_min,
           CASE WHEN passengers IS NULL THEN NULL ELSE r_dense END AS r_dense,
           CASE WHEN passengers IS NULL THEN NULL ELSE r_max END AS r_max,
           CASE WHEN passengers IS NULL THEN NULL ELSE CAST(r_min + r_max AS DOUBLE) / 2 END AS r_avg,
           CASE WHEN passengers IS NULL THEN NULL ELSE r_desc END AS r_desc,
           CASE WHEN passengers IS NULL THEN NULL ELSE zone_rank END AS zone_rank
    FROM (
        SELECT *,
               rank() OVER (ORDER BY passengers NULLS LAST) AS r_min,
               dense_rank() OVER (ORDER BY passengers NULLS LAST) AS r_dense,
               count(passengers) OVER () - rank() OVER (ORDER BY passengers DESC NULLS LAST) + 1 AS r_max,
               rank() OVER (ORDER BY passengers DESC NULLS LAST) AS r_desc,
               rank() OVER (PARTITION BY zone ORDER BY passengers NULLS LAST) AS zone_rank
        FROM trips
    )
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'window_rank.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT id,
           CASE WHEN count(fare) OVER two < 2 THEN NULL ELSE sum(fare) OVER two END AS sum2,
           CASE WHEN count(fare) OVER three < 1 THEN NULL ELSE avg(fare) OVER three END AS mean3,
           CASE WHEN count(passengers) OVER two < 2 THEN NULL ELSE min(passengers) OVER two END AS min2,
           CASE WHEN count(passengers) OVER three < 2 THEN NULL ELSE max(passengers) OVER three END AS max3
    FROM trips
    WINDOW two AS (ORDER BY id ROWS BETWEEN 1 PRECEDING AND CURRENT ROW),
           three AS (ORDER BY id ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)
    ORDER BY id
) TO 'window_rolling.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT id,
           lag(fare) OVER (ORDER BY id) AS prev,
           lead(fare, 2) OVER (ORDER BY id) AS next2,
           passengers - lag(passengers) OVER (ORDER BY id) AS step,
           lag(zone) OVER (ORDER BY id) AS prev_zone
    FROM trips
    ORDER BY id
) TO 'window_shift.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

-- The sinks: the rows a sink writes, read back from its file, are the
-- frame's own (the CSV and NDJSON copies read back with the types the engine
-- infers from text, which are the frame's for these columns).

COPY (FROM (SELECT id, zone, fare FROM trips) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST)
    TO 'sink_csv.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (SELECT id, zone, fare, paid FROM trips) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST)
    TO 'sink_ndjson.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (SELECT * FROM trips WHERE fare > 10) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST)
    TO 'sink_parquet.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (FROM trips) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST)
    TO 'sink_parquet_snappy.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

-- The string functions of the events table: whitespace is stripped as
-- polars strips it (the labels hold only spaces and tabs), a split is at the
-- separator's text, and text is read as a date or a time by ISO 8601 or by a
-- format, a text that does not match NULL where the read is not strict.

COPY (FROM (
    SELECT id, lower(label) AS lower, upper(label) AS upper, length(label) AS chars FROM events
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'str_case.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id, starts_with(label, 'so') AS starts, ends_with(label, 'st') AS ends, contains(label, 'e') AS has_e FROM events
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'str_match.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id,
           CAST(day_text AS DATE) AS day,
           CAST(at_text AS TIMESTAMP) AS "at",
           CAST(try_strptime(maybe_text, '%d/%m/%Y') AS DATE) AS maybe
    FROM events
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'str_parse.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id, string_split(label, '-') AS parts FROM events
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'str_split.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id, trim(label, ' ' || chr(9)) AS "both", ltrim(label, ' ') AS start, rtrim(label, 't ') AS "end" FROM events
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'str_strip.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

-- The temporal functions of the events table: a truncation keeps a date a
-- date; an epoch count is floored (days an INTEGER); a difference of two
-- times or two dates is whole seconds or days, truncated toward zero, or the
-- fractional days as a DOUBLE.

COPY (FROM (
    SELECT id,
           CAST(date_trunc('month', day) AS DATE) AS month,
           CAST(date_trunc('week', day) AS DATE) AS week,
           date_trunc('day', "at") AS at_day
    FROM events
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'dt_truncate.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id,
           CAST(floor(epoch(day) / 86400) AS INTEGER) AS days,
           epoch_us(CAST(day AS TIMESTAMP)) AS day_us,
           CAST(floor(epoch("at")) AS BIGINT) AS seconds,
           epoch_ms("at") AS millis
    FROM events
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'dt_epoch.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id,
           (epoch_us(ends) - epoch_us("at")) // 1000000 AS seconds,
           (epoch_us(ends) - epoch_us("at")) // 86400000000 AS days,
           CAST(epoch_us(ends) - epoch_us("at") AS DOUBLE) / 86400000000 AS fraction,
           CAST(due - day AS BIGINT) AS due_in
    FROM events
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'dt_total.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
