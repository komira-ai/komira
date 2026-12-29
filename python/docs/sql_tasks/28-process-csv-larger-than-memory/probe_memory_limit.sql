-- The form komira does not have yet: a statement that caps the memory the
-- queries after it may use, as DuckDB's SET memory_limit does. The cap is
-- an option of the session in the SDKs today. It must fail with the line
-- of probe_memory_limit.error.txt.
COPY (
  SELECT 1 AS id, 'Oslo' AS city, 5 AS amount
  UNION ALL SELECT 2, 'Lima', 7
) TO 'sales.csv' (FORMAT csv, HEADER true);

SET memory_limit = '1GB';

SELECT count(*) AS n FROM read_csv('sales.csv');
