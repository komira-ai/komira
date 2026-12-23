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
-- is not DuckDB's (an Int32 sum, a Float32 mean, an Int32 literal).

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
    SELECT id,
           CAST(trunc(id / passengers) AS BIGINT) AS per,
           CAST(trunc(passengers / 2) AS INTEGER) AS half
    FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'integer_division.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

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
    SELECT * FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'scan_parquet.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT zone, fare AS price, id FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'select.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);

COPY (FROM (
    SELECT id, CAST(1 AS INTEGER) AS one, CAST(2.5 AS DOUBLE) AS half FROM trips
) ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST) TO 'select_literal.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
