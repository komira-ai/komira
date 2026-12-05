-- The form komira does not have yet: the median of a column
-- (komira-ai/komira#2367).
COPY (
  SELECT 'a' AS item, 10 AS price
  UNION ALL SELECT 'b', 20
  UNION ALL SELECT 'c', 30
) TO 'prices.csv' (FORMAT csv, HEADER true);

SELECT median(price) AS median FROM read_csv('prices.csv');
