-- The two input files, made by COPY over a query of literal rows. Both have
-- the same columns. NULLIF(0, 0) is an integer NULL, which COPY writes as an
-- empty field and read_csv reads back as NULL.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 9 AS amt
  UNION ALL SELECT 2, 'Bo', 7
) TO 'jan.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 3 AS id, 'Cy' AS name, 4 AS amt
  UNION ALL SELECT 4, 'Di', NULLIF(0, 0)
) TO 'feb.csv' (FORMAT csv, HEADER true);

-- UNION ALL stacks the rows of one query after the rows of the other. The
-- columns match by position, so each SELECT lists them in the same order.
SELECT id, name, amt FROM read_csv('jan.csv')
UNION ALL
SELECT id, name, amt FROM read_csv('feb.csv')
ORDER BY id;

-- Tag each row with the table it came from.
SELECT 'jan' AS month, id, name, amt FROM read_csv('jan.csv')
UNION ALL
SELECT 'feb', id, name, amt FROM read_csv('feb.csv')
ORDER BY id;

-- UNION ALL keeps every row, UNION drops the rows that repeat. Here a file
-- is stacked on itself.
SELECT count(*) AS union_all_rows
FROM (
  SELECT id, name, amt FROM read_csv('jan.csv')
  UNION ALL
  SELECT id, name, amt FROM read_csv('jan.csv')
) AS t;

SELECT count(*) AS union_rows
FROM (
  SELECT id, name, amt FROM read_csv('jan.csv')
  UNION
  SELECT id, name, amt FROM read_csv('jan.csv')
) AS t;
