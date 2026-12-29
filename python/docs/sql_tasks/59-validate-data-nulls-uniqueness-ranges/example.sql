-- The input file, made by COPY over a query of literal rows: a missing age,
-- an id used twice, ages outside 0..120, and one at 120. NULLIF(0, 0) is an
-- integer NULL, which COPY writes as an empty field and read_csv reads back
-- as NULL.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 34 AS age
  UNION ALL SELECT 2, 'Bo', NULLIF(0, 0)
  UNION ALL SELECT 3, 'Cy', 29
  UNION ALL SELECT 3, 'Di', 150
  UNION ALL SELECT 5, 'Eva', 41
  UNION ALL SELECT 6, 'Ed', -2
  UNION ALL SELECT 7, 'Flo', 120
) TO 'people.csv' (FORMAT csv, HEADER true);

-- One count per rule, of the rows that break it; 0 means the rule holds.
-- A comparison such as age < 0 is never true for a NULL age, so the nulls
-- are counted by a rule of their own.
SELECT rule, CASE WHEN bad = 0 THEN 'ok' ELSE 'FAIL' END AS result, bad
FROM (
  SELECT 'name is null' AS rule, count(*) AS bad
  FROM read_csv('people.csv') WHERE name IS NULL
  UNION ALL SELECT 'age is null', count(*)
  FROM read_csv('people.csv') WHERE age IS NULL
  UNION ALL SELECT 'age outside 0..120', count(*)
  FROM read_csv('people.csv') WHERE age < 0 OR age > 120
  UNION ALL SELECT 'id repeated', count(*)
  FROM (SELECT id FROM read_csv('people.csv') GROUP BY id HAVING count(*) > 1) AS d
) AS checks
ORDER BY rule;

-- The rows that break the null and range rules, not just their count.
SELECT id, name, age
FROM read_csv('people.csv')
WHERE name IS NULL OR age IS NULL OR age < 0 OR age > 120
ORDER BY id, name;

-- The rows whose id is used more than once, from a window count.
SELECT id, name, age
FROM (
  SELECT id, name, age, count(*) OVER (PARTITION BY id) AS n
  FROM read_csv('people.csv')
) AS counted
WHERE n > 1
ORDER BY id, name;
