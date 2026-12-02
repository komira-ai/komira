-- Two versions of a small stock table, keyed by id, made by COPY over a
-- query of literal rows. Row 5's old qty is missing: NULLIF(0, 0) is an
-- integer NULL, which COPY writes as an empty field and read_csv reads back
-- as NULL.
COPY (
  SELECT 1 AS id, 10 AS qty
  UNION ALL SELECT 2, 5
  UNION ALL SELECT 3, 7
  UNION ALL SELECT 5, NULLIF(0, 0)
) TO 'stock_old.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 2 AS id, 5 AS qty
  UNION ALL SELECT 3, 9
  UNION ALL SELECT 4, 3
  UNION ALL SELECT 5, 4
) TO 'stock_new.csv' (FORMAT csv, HEADER true);

-- A FULL JOIN on the key lines the versions up. A row with no partner was
-- removed or added; a row whose two values differ changed. The last two
-- tests catch a NULL against a number, which <> does not.
SELECT coalesce(o.id, n.id) AS key_id,
  CASE WHEN n.id IS NULL THEN 'removed'
    WHEN o.id IS NULL THEN 'added' ELSE 'changed' END AS kind,
  o.qty AS old_qty, n.qty AS new_qty
FROM read_csv('stock_old.csv') AS o FULL JOIN read_csv('stock_new.csv') AS n
  ON o.id = n.id
WHERE o.id IS NULL OR n.id IS NULL OR o.qty <> n.qty
  OR (o.qty IS NULL AND n.qty IS NOT NULL)
  OR (o.qty IS NOT NULL AND n.qty IS NULL)
ORDER BY key_id;

-- o.qty <> n.qty alone is NULL, not true, when one side is NULL: it finds
-- row 3 and misses row 5.
SELECT o.id AS id
FROM read_csv('stock_old.csv') AS o JOIN read_csv('stock_new.csv') AS n
  ON o.id = n.id
WHERE o.qty <> n.qty
ORDER BY id;

-- EXCEPT compares whole rows: the rows of one version that the other does
-- not hold.
SELECT id, qty FROM read_csv('stock_old.csv')
EXCEPT SELECT id, qty FROM read_csv('stock_new.csv')
ORDER BY id;

SELECT id, qty FROM read_csv('stock_new.csv')
EXCEPT SELECT id, qty FROM read_csv('stock_old.csv')
ORDER BY id;
