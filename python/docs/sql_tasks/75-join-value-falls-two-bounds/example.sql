-- The two input files, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS id, 5 AS reading
  UNION ALL SELECT 2, 10
  UNION ALL SELECT 3, 19
  UNION ALL SELECT 4, 25
  UNION ALL SELECT 5, 40
) TO 'readings.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 'low' AS band, 0 AS lo, 9 AS hi
  UNION ALL SELECT 'mid', 10, 19
  UNION ALL SELECT 'high', 20, 29
) TO 'bands.csv' (FORMAT csv, HEADER true);

-- A range join: ON takes a condition between the two tables, not only
-- an equality. BETWEEN includes both bounds. read_csv reads each file in
-- the query itself.
SELECT r.id AS id, r.reading AS reading, b.band AS band
FROM read_csv('readings.csv') AS r JOIN read_csv('bands.csv') AS b
  ON r.reading BETWEEN b.lo AND b.hi
ORDER BY r.id;

-- The same join with two comparisons: here the upper bound is excluded.
SELECT r.id AS id, b.band AS band
FROM read_csv('readings.csv') AS r JOIN read_csv('bands.csv') AS b
  ON r.reading >= b.lo AND r.reading < b.hi
ORDER BY r.id;
