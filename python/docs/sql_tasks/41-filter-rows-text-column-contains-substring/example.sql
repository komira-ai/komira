-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS id, 'Red Widget' AS name
  UNION ALL SELECT 2, 'blue widget'
  UNION ALL SELECT 3, 'Gadget (large)'
  UNION ALL SELECT 4, 'Widget Pro'
  UNION ALL SELECT 5, 'Gizmo'
) TO 'products.csv' (FORMAT csv, HEADER true);

-- LIKE matches a pattern, where % is any text; it is case-sensitive.
SELECT id, name FROM read_csv('products.csv') WHERE name LIKE '%Widget%' ORDER BY id;

-- contains() matches the text itself, so ( needs no escaping.
SELECT id, name FROM read_csv('products.csv') WHERE contains(name, '(large)') ORDER BY id;

-- Case-insensitive: ILIKE.
SELECT id, name FROM read_csv('products.csv') WHERE name ILIKE '%widget%' ORDER BY id;

-- starts_with() matches the start of the text.
SELECT id, name FROM read_csv('products.csv') WHERE starts_with(name, 'Widget') ORDER BY id;

-- NOT LIKE keeps the rows that do not match.
SELECT id, name FROM read_csv('products.csv') WHERE name NOT LIKE '%Widget%' ORDER BY id;
