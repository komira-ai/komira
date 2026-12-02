-- The form komira does not have yet: split_part, which takes the piece at a
-- position of a string split on a separator. It must fail with the line of
-- probe_split_part.error.txt.
COPY (
  SELECT 1 AS id, 'Ana Smith' AS full_name
) TO 'people.csv' (FORMAT csv, HEADER true);

SELECT id,
  split_part(full_name, ' ', 1) AS first,
  split_part(full_name, ' ', 2) AS last
FROM read_csv('people.csv');
