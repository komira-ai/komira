-- The input file, made by COPY over a query of literal rows. Bo has no
-- middle initial: QUOTE '' writes the empty string as an empty field, which
-- read_csv reads back as NULL.
COPY (
  SELECT 1 AS id, 'Ana' AS first, 'Q' AS middle, 'Diaz' AS last
  UNION ALL SELECT 2, 'Bo', '', 'Lee'
  UNION ALL SELECT 3, 'Cy', 'R', 'Ito'
) TO 'people.csv' (FORMAT csv, HEADER true, QUOTE '');

-- concat joins the values as they are.
SELECT id, concat(first, ' ', last) AS name
FROM read_csv('people.csv')
ORDER BY id;

-- concat_ws puts a separator between the values and skips a missing one.
SELECT id, concat_ws(' ', first, middle, last) AS name
FROM read_csv('people.csv')
ORDER BY id;

-- || joins two values and gives NULL when either is NULL: Bo has no middle
-- initial, so the whole name is NULL.
SELECT id, first || ' ' || middle || ' ' || last AS name
FROM read_csv('people.csv')
ORDER BY id;
