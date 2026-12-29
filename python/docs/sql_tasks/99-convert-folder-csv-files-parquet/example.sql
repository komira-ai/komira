-- CSV files with the same columns, made by COPY over a query of literal
-- rows. SQL makes no folder, so the files sit in the working folder.
COPY (
  SELECT 1 AS order_id, 'apple' AS item, 3 AS qty
  UNION ALL SELECT 2, 'pear', 5
) TO 'jan.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 3 AS order_id, 'apple' AS item, 2 AS qty
  UNION ALL SELECT 4, 'fig', 7
  UNION ALL SELECT 5, 'pear', 1
) TO 'feb.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 6 AS order_id, 'fig' AS item, 4 AS qty
) TO 'mar.csv' (FORMAT csv, HEADER true);

-- One Parquet file per CSV file: COPY writes the rows read_csv reads, and
-- answers how many it wrote.
COPY (SELECT * FROM read_csv('feb.csv')) TO 'feb.parquet' (FORMAT parquet);

COPY (SELECT * FROM read_csv('jan.csv')) TO 'jan.parquet' (FORMAT parquet);

COPY (SELECT * FROM read_csv('mar.csv')) TO 'mar.parquet' (FORMAT parquet);

-- Read one of the new files back.
SELECT *
FROM read_parquet('feb.parquet')
ORDER BY order_id;

-- The new files read as one table through a pattern.
SELECT count(*) AS n, sum(qty) AS qty
FROM read_parquet('./*.parquet');
