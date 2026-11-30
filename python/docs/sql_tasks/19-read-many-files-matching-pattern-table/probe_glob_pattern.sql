-- The form komira does not have yet: one name with a wildcard that reads
-- every CSV file it matches (komira-ai/komira#2385).
COPY (
  SELECT 1 AS id, 25 AS amt
) TO 'sales_jan.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 2 AS id, 15 AS amt
) TO 'sales_feb.csv' (FORMAT csv, HEADER true);

SELECT count(*) AS n FROM read_csv('sales_*.csv');
