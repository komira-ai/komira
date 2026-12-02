-- The form komira does not have yet: one pattern that reads every CSV file of
-- the folder, written to one Parquet file (komira-ai/komira#2385).
COPY (
  SELECT 1 AS order_id, 'apple' AS item, 3 AS qty
) TO 'jan.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 2 AS order_id, 'pear' AS item, 5 AS qty
) TO 'feb.csv' (FORMAT csv, HEADER true);

COPY (SELECT * FROM read_csv('./*.csv')) TO 'sales.parquet' (FORMAT parquet);
