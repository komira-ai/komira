-- A CSV file and a Parquet file to query, made by COPY over a query of
-- literal rows.
COPY (
  SELECT 1 AS id, 'east' AS region, 120 AS amount
  UNION ALL SELECT 2, 'west', 80
  UNION ALL SELECT 3, 'east', 45
  UNION ALL SELECT 4, 'north', 200
  UNION ALL SELECT 5, 'west', 150
) TO 'sales.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 'east' AS region, 100 AS target
  UNION ALL SELECT 'west', 100
  UNION ALL SELECT 'north', 150
) TO 'targets.parquet' (FORMAT parquet);

-- The file's name in FROM: the reader is chosen by its extension.
SELECT region, count(*) AS orders, min(amount) AS smallest, max(amount) AS biggest
FROM 'sales.csv'
GROUP BY region
ORDER BY region;

-- read_parquet and read_csv name the reader.
SELECT * FROM read_parquet('targets.parquet') ORDER BY region;

-- A CSV file joined with a Parquet file, in one query.
SELECT s.id AS id, s.region AS region, s.amount AS amount, t.target AS target
FROM read_csv('sales.csv') AS s JOIN read_parquet('targets.parquet') AS t
  ON s.region = t.region
WHERE s.amount > t.target
ORDER BY s.id;

-- A table that is no file: WITH names a query, and the next query reads it.
WITH big AS (
  SELECT id, amount FROM 'sales.csv' WHERE amount > 100
)
SELECT id, amount FROM big ORDER BY id;
