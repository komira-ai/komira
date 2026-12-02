-- The input files, made by COPY over queries of literal rows: sales whose
-- category is spelled several ways, and a table of known misspellings and
-- what each should become.
COPY (
  SELECT 1 AS id, 'Books' AS category, 10 AS amount
  UNION ALL SELECT 2, '  books', 20
  UNION ALL SELECT 3, 'BOOKS ', 5
  UNION ALL SELECT 4, 'Toys', 7
  UNION ALL SELECT 5, 'toys', 8
  UNION ALL SELECT 6, 'Tys', 3
  UNION ALL SELECT 7, 'Games', 4
  UNION ALL SELECT 8, 'games', 6
) TO 'sales.csv' (FORMAT csv, HEADER true);
COPY (
  SELECT 'tys' AS raw, 'toys' AS clean
) TO 'fixes.csv' (FORMAT csv, HEADER true);

-- The spellings as they are, each between brackets to show its spaces:
-- eight values for three categories.
SELECT concat('[', category, ']') AS category, count(*) AS n
FROM read_csv('sales.csv')
GROUP BY category
ORDER BY category;

-- trim and lower, then map the known misspellings through the lookup
-- table: LEFT JOIN keeps every sale, and coalesce keeps the cleaned value
-- where the table has no fix for it.
SELECT coalesce(f.clean, c.category) AS category, sum(c.amount) AS total
FROM (
  SELECT lower(trim(category)) AS category, amount
  FROM read_csv('sales.csv')
) AS c
LEFT JOIN read_csv('fixes.csv') AS f ON c.category = f.raw
GROUP BY 1
ORDER BY 1;

-- For a few fixes, a CASE does it without a table.
SELECT category, count(*) AS n
FROM (
  SELECT CASE WHEN lower(trim(category)) = 'tys' THEN 'toys'
    ELSE lower(trim(category)) END AS category
  FROM read_csv('sales.csv')
) AS cleaned
GROUP BY category
ORDER BY category;
