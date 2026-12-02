-- The input file, made by COPY over a query of literal rows: names with
-- spaces at their ends, mixed case and a hyphen.
COPY (
  SELECT 1 AS id, '  Ana SMITH ' AS name
  UNION ALL SELECT 2, 'bo-JONES'
  UNION ALL SELECT 3, ' cy   LEE'
) TO 'people.csv' (FORMAT csv, HEADER true);

-- lower, trim and replace compose as functions: trim takes the spaces off
-- both ends, lower the case, and replace turns each '-' into a space.
SELECT id, replace(lower(trim(name)), '-', ' ') AS name
FROM read_csv('people.csv')
ORDER BY id;

-- trim leaves the spaces inside a value: the lengths before and after.
SELECT id, length(name) AS before, length(trim(name)) AS after
FROM read_csv('people.csv')
ORDER BY id;
