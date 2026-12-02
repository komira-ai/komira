-- The form komira does not have yet: the || operator. It must fail with the
-- line of probe_pipe_operator.error.txt.
COPY (
  SELECT 1 AS id, 'Ana' AS first, 'Diaz' AS last
) TO 'people.csv' (FORMAT csv, HEADER true);

SELECT first || ' ' || last AS name FROM read_csv('people.csv');
