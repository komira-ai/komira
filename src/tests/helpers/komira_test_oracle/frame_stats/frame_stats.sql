-- The frame statistics' input and DuckDB's answers to it (frame_stats in
-- BUCK): `stats` is a table of a group key `k`, an integer column `x` and a
-- float column `f`, with NULLs in both. Its groups are the edges each
-- statistic has: k = 1 holds an odd count of x (the median is the middle
-- value) and a NULL; k = 2 an even count (the median and the quantiles
-- interpolate); k = 3 one value (the sample deviation and variance are NULL,
-- the population ones 0); k = 4 only NULLs (every statistic is NULL); and
-- k = 5 a wide spread, negative values and 1e10. No group key is NULL.
--
-- `answers` holds, for each column, one row of the median, the sample and
-- the population standard deviation and variance, and quantile_cont at 0,
-- 0.25, 0.9 and 1: over every row (scope 'all'), per group (scope 'group',
-- with its k) and over no row (scope 'none', a filter no row passes). Each
-- answer is a DOUBLE.
CREATE TABLE stats AS
SELECT * FROM (VALUES
    (CAST(1 AS BIGINT), CAST(10 AS BIGINT), CAST(1.5 AS DOUBLE)),
    (1, 20, 2.25),
    (1, 20, NULL),
    (1, 30, -4.0),
    (1, 50, 8.0),
    (1, NULL, 0.125),
    (2, 7, 0.5),
    (2, 3, 0.25),
    (3, 42, 6.5),
    (4, NULL, NULL),
    (4, NULL, NULL),
    (5, -5, 1e10),
    (5, 100, -2.5),
    (5, 0, 3.0),
    (5, 15, 7.75)
) AS t(k, x, f);

CREATE TABLE answers AS
SELECT 'all' AS scope, CAST(NULL AS BIGINT) AS k, 'x' AS col,
       CAST(median(x) AS DOUBLE) AS median,
       stddev_samp(x) AS std, var_samp(x) AS var,
       stddev_pop(x) AS std_pop, var_pop(x) AS var_pop,
       CAST(quantile_cont(x, 0.0) AS DOUBLE) AS q0,
       CAST(quantile_cont(x, 0.25) AS DOUBLE) AS q25,
       CAST(quantile_cont(x, 0.9) AS DOUBLE) AS q90,
       CAST(quantile_cont(x, 1.0) AS DOUBLE) AS q100
FROM stats
UNION ALL
SELECT 'all' AS scope, CAST(NULL AS BIGINT) AS k, 'f' AS col,
       CAST(median(f) AS DOUBLE) AS median,
       stddev_samp(f) AS std, var_samp(f) AS var,
       stddev_pop(f) AS std_pop, var_pop(f) AS var_pop,
       CAST(quantile_cont(f, 0.0) AS DOUBLE) AS q0,
       CAST(quantile_cont(f, 0.25) AS DOUBLE) AS q25,
       CAST(quantile_cont(f, 0.9) AS DOUBLE) AS q90,
       CAST(quantile_cont(f, 1.0) AS DOUBLE) AS q100
FROM stats
UNION ALL
SELECT 'group' AS scope, k, 'x' AS col,
       CAST(median(x) AS DOUBLE) AS median,
       stddev_samp(x) AS std, var_samp(x) AS var,
       stddev_pop(x) AS std_pop, var_pop(x) AS var_pop,
       CAST(quantile_cont(x, 0.0) AS DOUBLE) AS q0,
       CAST(quantile_cont(x, 0.25) AS DOUBLE) AS q25,
       CAST(quantile_cont(x, 0.9) AS DOUBLE) AS q90,
       CAST(quantile_cont(x, 1.0) AS DOUBLE) AS q100
FROM stats GROUP BY k
UNION ALL
SELECT 'group' AS scope, k, 'f' AS col,
       CAST(median(f) AS DOUBLE) AS median,
       stddev_samp(f) AS std, var_samp(f) AS var,
       stddev_pop(f) AS std_pop, var_pop(f) AS var_pop,
       CAST(quantile_cont(f, 0.0) AS DOUBLE) AS q0,
       CAST(quantile_cont(f, 0.25) AS DOUBLE) AS q25,
       CAST(quantile_cont(f, 0.9) AS DOUBLE) AS q90,
       CAST(quantile_cont(f, 1.0) AS DOUBLE) AS q100
FROM stats GROUP BY k
UNION ALL
SELECT 'none' AS scope, CAST(NULL AS BIGINT) AS k, 'x' AS col,
       CAST(median(x) AS DOUBLE) AS median,
       stddev_samp(x) AS std, var_samp(x) AS var,
       stddev_pop(x) AS std_pop, var_pop(x) AS var_pop,
       CAST(quantile_cont(x, 0.0) AS DOUBLE) AS q0,
       CAST(quantile_cont(x, 0.25) AS DOUBLE) AS q25,
       CAST(quantile_cont(x, 0.9) AS DOUBLE) AS q90,
       CAST(quantile_cont(x, 1.0) AS DOUBLE) AS q100
FROM stats WHERE k > 100
UNION ALL
SELECT 'none' AS scope, CAST(NULL AS BIGINT) AS k, 'f' AS col,
       CAST(median(f) AS DOUBLE) AS median,
       stddev_samp(f) AS std, var_samp(f) AS var,
       stddev_pop(f) AS std_pop, var_pop(f) AS var_pop,
       CAST(quantile_cont(f, 0.0) AS DOUBLE) AS q0,
       CAST(quantile_cont(f, 0.25) AS DOUBLE) AS q25,
       CAST(quantile_cont(f, 0.9) AS DOUBLE) AS q90,
       CAST(quantile_cont(f, 1.0) AS DOUBLE) AS q100
FROM stats WHERE k > 100;

COPY (SELECT * FROM stats) TO 'stats.parquet' (FORMAT parquet);
COPY (SELECT * FROM answers ORDER BY scope, k, col) TO 'answers.parquet' (FORMAT parquet);
