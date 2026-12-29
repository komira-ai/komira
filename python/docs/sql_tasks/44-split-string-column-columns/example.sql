-- The input file, made by COPY over a query of literal rows. Cy has one
-- name only.
COPY (
  SELECT 1 AS id, 'Ana Smith' AS full_name
  UNION ALL SELECT 2, 'Bo Lee'
  UNION ALL SELECT 3, 'Cy'
) TO 'people.csv' (FORMAT csv, HEADER true);

-- One regexp_extract per part, each taking one capture group of the same
-- pattern, beside the name they come from. A part the string lacks is '',
-- printed as nothing.
SELECT id,
  regexp_extract(full_name, '^(\S+) ?(.*)$', 1) AS first,
  regexp_extract(full_name, '^(\S+) ?(.*)$', 2) AS last,
  full_name
FROM read_csv('people.csv')
ORDER BY id;
