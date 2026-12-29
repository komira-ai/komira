-- The input file, made by COPY over a query of literal rows. Every value is
-- text; count and level hold some that are not numbers, and sensor d has
-- empty fields.
COPY (
  SELECT 'a' AS sensor, '12' AS count, '12.5' AS level
  UNION ALL SELECT 'b', 'oops', 'n/a'
  UNION ALL SELECT 'c', '7', '7'
  UNION ALL SELECT 'd', '', ''
  UNION ALL SELECT 'e', '3', '3.25'
) TO 'readings.csv' (FORMAT csv, HEADER true);

-- The columns read back as text.
SELECT sensor, count, level
FROM read_csv('readings.csv')
ORDER BY sensor;

-- Keep a value only where it reads as a number, an empty field where it
-- does not, and write the result to a new file.
COPY (
  SELECT sensor,
    CASE WHEN regexp_full_match(count, '[+-]?[0-9]+') THEN count ELSE '' END AS count,
    CASE WHEN regexp_full_match(level, '[+-]?[0-9]+(\.[0-9]+)?') THEN level ELSE '' END AS level
  FROM read_csv('readings.csv')
) TO 'numbers.csv' (FORMAT csv, HEADER true);

-- The new file reads count as integers and level as doubles, NULL in the
-- empty fields. level is shown in hundredths, an integer, because a double
-- prints differently from Python and from TypeScript.
SELECT sensor, count, CAST(round(level * 100) AS BIGINT) AS level_x100
FROM read_csv('numbers.csv')
ORDER BY sensor;

-- The converted columns are numbers, so they aggregate: NULLs are skipped.
SELECT count_sum, CAST(round(level_mean * 100) AS BIGINT) AS level_mean_x100
FROM (
  SELECT sum(count) AS count_sum, avg(level) AS level_mean
  FROM read_csv('numbers.csv')
) AS totals;
