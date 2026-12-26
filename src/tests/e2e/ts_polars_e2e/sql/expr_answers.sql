-- Each program of node/tests/frame_expr_programs.ts written in SQL over the
-- tables of trips.sql, its answer written as <program>.tsv in the form
-- answers.sql describes. A group of expressions is one table macro, read over
-- the table and, for `<program>_empty`, over its copy with no row.
--
-- What polars answers where SQL answers otherwise is spelled out: extract is
-- NULL where the pattern does not match (regexp_extract gives ''); the
-- square root of a negative number is NaN (sqrt raises); round goes to the
-- even digit on a tie unless told; a cast from text reads only an optional
-- sign and digits as an integer, and only a decimal number, inf, infinity or
-- nan as a float, and is NULL for any other text; and each result has the
-- type the frame gives it.

CREATE TABLE trips_none AS FROM trips LIMIT 0;
CREATE TABLE events_none AS FROM events LIMIT 0;
CREATE TABLE amounts_none AS FROM amounts LIMIT 0;

CREATE MACRO aggregate_len(t) AS TABLE
    SELECT count(*) AS len,
           coalesce(sum(CASE WHEN paid THEN 1 ELSE 0 END), 0) AS paid
    FROM query_table(t);

CREATE MACRO case_when(t) AS TABLE
    SELECT id,
           CASE WHEN fare >= 14 THEN 'large' WHEN fare > 9 THEN 'medium' ELSE 'small' END AS size,
           CASE WHEN paid THEN passengers ELSE 0 END AS paid_seats,
           CASE WHEN zone = 'north' THEN tip END AS north_tip,
           CASE WHEN fare IS NULL THEN NULL WHEN tip > 1 THEN fare ELSE CAST(passengers AS DOUBLE) END AS mixed,
           CASE WHEN NOT paid THEN NULL ELSE zone END AS paid_zone
    FROM query_table(t);

CREATE MACRO coalesced(t) AS TABLE
    SELECT id,
           coalesce(CAST(tip AS DOUBLE), fare) AS tip_or_fare,
           coalesce(zone, 'none') AS zone_or_none,
           coalesce(CAST(passengers AS DOUBLE), CAST(tip AS DOUBLE), 0) AS "first",
           fare AS alone
    FROM query_table(t);

CREATE MACRO filled(t) AS TABLE
    SELECT id,
           coalesce(fare, 0) AS fare,
           coalesce(passengers, -1) AS passengers,
           coalesce(zone, 'none') AS zone,
           coalesce(CAST(tip AS DOUBLE), fare) AS tip_or_fare,
           coalesce(fare * 2, 1.5) AS "double"
    FROM query_table(t);

CREATE MACRO listed(t) AS TABLE
    SELECT id,
           zone IN ('north', 'west') AS zones,
           passengers IN (1, 2, 3) AS sizes,
           fare IN (10, 20.5) AS fares,
           passengers = 2 AS two,
           false AS "none"
    FROM query_table(t);

CREATE MACRO computed(t) AS TABLE
    SELECT id,
           abs(fare - 12) AS off,
           abs(passengers) AS seats,
           CAST(abs(tip - 1) AS FLOAT) AS tip_off,
           round_even(fare / 3, 2) AS third,
           round_even(fare / 4, 0) AS quarter,
           CAST(round_even(CAST(tip AS DOUBLE), 1) AS FLOAT) AS tip_even,
           CAST(round(CAST(tip AS DOUBLE), 1) AS FLOAT) AS tip_away,
           passengers AS whole,
           sqrt(fare) AS root,
           CASE WHEN passengers < 0 THEN 'nan'::DOUBLE WHEN passengers >= 0 THEN sqrt(passengers) END AS seats_root,
           CAST(sqrt(CAST(tip AS DOUBLE)) AS FLOAT) AS tip_root,
           fare * fare AS square,
           CAST(passengers * passengers * passengers AS DOUBLE) AS cube,
           CAST(tip * tip AS FLOAT) AS tip_square
    FROM query_table(t);

CREATE MACRO matched(t) AS TABLE
    SELECT id,
           regexp_matches(label, '^[a-z]+-') AS dashed,
           regexp_matches(label, '(?i)east') AS east,
           regexp_matches(lower(label), 'east|gate') AS lowered,
           CASE WHEN regexp_matches(label, '([a-z]+)-([a-z]+)') THEN regexp_extract(label, '([a-z]+)-([a-z]+)', 2) END AS "second",
           CASE WHEN regexp_matches(day_text, '(\d{4})-(\d{2})') THEN regexp_extract(day_text, '(\d{4})-(\d{2})', 1) END AS "year",
           CASE WHEN regexp_matches(label, '[a-z]+') THEN regexp_extract(label, '[a-z]+', 0) END AS word,
           regexp_replace(label, '[aeiou]', '*') AS one,
           regexp_replace(label, '([aeiou])', '<\1>', 'g') AS "all",
           regexp_replace(label, '([a-z]+)-([a-z]+)', '\2\\$\1', 'g') AS swapped,
           regexp_replace(label, '-', '$1') AS one_text,
           replace(label, '-', '$1') AS all_text
    FROM query_table(t);

CREATE MACRO sliced(t) AS TABLE
    SELECT id,
           substring(label, 1, 3) AS head,
           substring(label, 3) AS rest,
           right(label, 4) AS tail,
           substring(label, 6, 2) AS middle,
           left(label, 0) AS nothing,
           substring(upper(label), 2, 4) AS "upper"
    FROM query_table(t);

CREATE MACRO joined(t) AS TABLE
    SELECT id,
           concat_ws('-', zone, passengers, 'x') AS dashed,
           concat_ws(',', zone, id) AS commas,
           zone || '/' || id AS whole,
           zone || zone AS twice
    FROM query_table(t);

CREATE MACRO parts(t) AS TABLE
    SELECT id,
           year(day) AS "year",
           month(day) AS "month",
           day(day) AS "day",
           year("at") AS at_year,
           month("at") AS at_month,
           day("at") AS at_day
    FROM query_table(t);

CREATE MACRO dated(t) AS TABLE
    SELECT id,
           day,
           DATE '2026-09-01' AS since,
           TIMESTAMP '2026-09-01 08:30:00.25' AS stamp,
           day - DATE '2026-09-01' AS days,
           CAST(trunc(epoch("at" - TIMESTAMP '2026-09-01 00:00:00')) AS BIGINT) AS seconds,
           "at" = TIMESTAMP '2026-12-31 12:00:00' AS listed,
           "at" >= DATE '2027-01-01' AS at_from,
           day < DATE '2027-01-01' AS day_until
    FROM query_table(t)
    WHERE day >= DATE '2026-10-01' AND "at" < TIMESTAMP '2028-01-01 00:00:00';

CREATE MACRO int_text(s) AS regexp_full_match(s, '[+-]?[0-9]+');
CREATE MACRO float_text(s) AS
    regexp_full_match(s, '[+-]?(([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][+-]?[0-9]+)?|(?i:inf|infinity|nan))');

CREATE MACRO read_numbers(t) AS TABLE
    SELECT id,
           CASE WHEN int_text(count_text) THEN try_cast(count_text AS BIGINT) END AS i64,
           CASE WHEN int_text(count_text) THEN try_cast(count_text AS INTEGER) END AS i32,
           CASE WHEN float_text(value_text) THEN try_cast(value_text AS DOUBLE) END AS f64,
           CASE WHEN float_text(value_text) THEN try_cast(value_text AS FLOAT) END AS f32
    FROM query_table(t);

CREATE MACRO decimals(t) AS TABLE
    SELECT id, CAST(price AS DOUBLE) AS price, CAST(price AS DOUBLE) * 2 AS "double" FROM query_table(t);

COPY (FROM aggregate_len('trips') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'aggregate_len.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM aggregate_len('trips_none') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'aggregate_len_empty.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM case_when('trips') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'case_when.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM case_when('trips_none') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'case_when_empty.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM decimals('amounts') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'cast_decimal.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM decimals('amounts_none') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'cast_decimal_empty.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM read_numbers('amounts') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'cast_text.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM read_numbers('amounts_none') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'cast_text_empty.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM coalesced('trips') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'coalesce.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM coalesced('trips_none') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'coalesce_empty.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM dated('events') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'date_literals.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM dated('events_none') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'date_literals_empty.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM parts('events') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'dt_parts.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM parts('events_none') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'dt_parts_empty.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM filled('trips') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'fill_null.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM filled('trips_none') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'fill_null_empty.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM listed('trips') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'in_list.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM listed('trips_none') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'in_list_empty.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM computed('trips') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'math_functions.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM computed('trips_none') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'math_functions_empty.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM matched('events') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'regexp.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM matched('events_none') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'regexp_empty.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM joined('trips') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'str_concat.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM joined('trips_none') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'str_concat_empty.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM sliced('events') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'str_slice.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
COPY (FROM sliced('events_none') ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'str_slice_empty.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id, CAST(count_text AS INTEGER) AS i32, CAST(value_text AS DOUBLE) AS f64 FROM amounts WHERE id <= 3
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'cast_text_strict.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (
    SELECT id,
           last_value(fare IGNORE NULLS) OVER (ORDER BY id ROWS UNBOUNDED PRECEDING) AS ffill,
           first_value(fare IGNORE NULLS) OVER (ORDER BY id ROWS BETWEEN CURRENT ROW AND UNBOUNDED FOLLOWING) AS bfill
    FROM trips ORDER BY id
) TO 'fill_null_strategy.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT zone,
           count(*) AS len,
           count(*) * 2 AS twice,
           coalesce(sum(CASE WHEN paid THEN fare ELSE 0 END), 0) AS paid_fare,
           round_even(sqrt(coalesce(sum(fare), 0)), 3) AS root
    FROM trips GROUP BY zone
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'group_by_case_len.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    FROM trips WHERE NOT (zone IN ('north', 'south'))
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'in_list_filter.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id FROM events WHERE regexp_matches(label, '(?i)^e|-')
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'regexp_filter.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
