-- The input files, made by COPY over a query of literal rows: one Parquet
-- file per month, all with the same columns, and a Parquet file that does
-- not match the pattern. The same rows go in CSV files too.
COPY (
  SELECT 1 AS id, 'a' AS name, 25 AS amt
  UNION ALL SELECT 2, 'b', 35
) TO 'sales_jan.parquet' (FORMAT parquet);

COPY (
  SELECT 3 AS id, 'c' AS name, 15 AS amt
  UNION ALL SELECT 4, 'd', 10
) TO 'sales_feb.parquet' (FORMAT parquet);

COPY (
  SELECT 5 AS id, 'e' AS name, 5 AS amt
  UNION ALL SELECT 6, 'f', 45
) TO 'sales_mar.parquet' (FORMAT parquet);

COPY (
  SELECT 9 AS id, 'skip' AS name, 90 AS amt
) TO 'notes.parquet' (FORMAT parquet);

COPY (
  SELECT 1 AS id, 'a' AS name, 25 AS amt
  UNION ALL SELECT 2, 'b', 35
) TO 'sales_jan.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 3 AS id, 'c' AS name, 15 AS amt
  UNION ALL SELECT 4, 'd', 10
) TO 'sales_feb.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 5 AS id, 'e' AS name, 5 AS amt
  UNION ALL SELECT 6, 'f', 45
) TO 'sales_mar.csv' (FORMAT csv, HEADER true);

-- Parquet: the pattern goes in the path, and every file it matches reads as
-- one table. notes.parquet does not match.
SELECT id, name, amt
FROM read_parquet('./sales_*.parquet')
ORDER BY id;

-- The files read as one table, so an aggregate runs over all of them.
SELECT count(*) AS n, sum(amt) AS total
FROM read_parquet('./sales_*.parquet');

-- CSV has no pattern yet: name each file and stack them with UNION ALL.
SELECT id, name, amt
FROM (
  SELECT id, name, amt FROM read_csv('sales_jan.csv')
  UNION ALL SELECT id, name, amt FROM read_csv('sales_feb.csv')
  UNION ALL SELECT id, name, amt FROM read_csv('sales_mar.csv')
) AS months
ORDER BY id;
