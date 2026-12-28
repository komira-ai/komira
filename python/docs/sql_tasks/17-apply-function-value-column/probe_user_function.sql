-- The form komira does not have yet: call a function of your own on a column.
-- It must fail with the line of probe_user_function.error.txt.
COPY (
  SELECT 'ana' AS name, 1050 AS price
  UNION ALL SELECT 'bo', 325
) TO 'items.csv' (FORMAT csv, HEADER true);

SELECT name, shout(name) AS loud
FROM read_csv('items.csv')
ORDER BY name;
