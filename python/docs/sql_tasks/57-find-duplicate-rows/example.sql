-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 'ana@example.com' AS email
  UNION ALL SELECT 2, 'Bo', 'bo@example.com'
  UNION ALL SELECT 3, 'Ana B', 'ana@example.com'
  UNION ALL SELECT 4, 'Cy', 'cy@example.com'
  UNION ALL SELECT 5, 'Bo', 'bo@example.com'
  UNION ALL SELECT 6, 'Bo', 'bo@example.com'
) TO 'people.csv' (FORMAT csv, HEADER true);

-- Group by the columns that define a duplicate and keep the groups seen
-- twice or more.
SELECT email, count(*) AS n
FROM read_csv('people.csv')
GROUP BY email
HAVING count(*) > 1
ORDER BY email;

-- The key is every column named: name and email together find only Bo.
SELECT name, email, count(*) AS n
FROM read_csv('people.csv')
GROUP BY name, email
HAVING count(*) > 1
ORDER BY name, email;

-- A window count keeps every row of each duplicated group, whole.
SELECT id, name, email
FROM (
  SELECT id, name, email, count(*) OVER (PARTITION BY email) AS n
  FROM read_csv('people.csv')
) AS counted
WHERE n > 1
ORDER BY id;

-- Only the extra copies: number the rows of each group and keep the later
-- ones, so the first row of a group is not reported.
SELECT id, name, email
FROM (
  SELECT id, name, email,
    row_number() OVER (PARTITION BY name, email ORDER BY id) AS rn
  FROM read_csv('people.csv')
) AS numbered
WHERE rn > 1
ORDER BY id;
