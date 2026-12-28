-- A pipe-separated file and a semicolon-separated one, each with a header
-- line, made by COPY over a query of literal rows: DELIMITER names the
-- character written between the cells.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 3 AS qty
  UNION ALL SELECT 2, 'Bo', 5
) TO 'orders.psv' (FORMAT csv, DELIMITER '|', HEADER true);

COPY (
  SELECT 3 AS id, 'Cy' AS name, 7 AS qty
  UNION ALL SELECT 4, 'Di', 2
) TO 'orders_eu.csv' (FORMAT csv, DELIMITER ';', HEADER true);

-- read_csv takes the delimiter as delim.
SELECT *
FROM read_csv('orders.psv', delim = '|')
ORDER BY id;

SELECT *
FROM read_csv('orders_eu.csv', delim = ';')
ORDER BY id;

-- No header line: HEADER false writes none, and header = false reads every
-- line as a row, the columns named column0, column1, ... as DuckDB names
-- them.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 3 AS qty
  UNION ALL SELECT 2, 'Bo, Jr.', 5
) TO 'scores.csv' (FORMAT csv, HEADER false);

SELECT *
FROM read_csv('scores.csv', header = false)
ORDER BY column0;

-- Lines above the header: the file's first line is a note. DELIMITER '|'
-- writes each line's one cell as it is, commas and all, and skip = 1 drops
-- the note, so the next line holds the column names.
COPY (
  SELECT line
  FROM (
    SELECT 1 AS k, 'exported by the till' AS line
    UNION ALL SELECT 2, 'id,name'
    UNION ALL SELECT 3, '1,Ana'
    UNION ALL SELECT 4, '2,Bo'
  ) AS lines
  ORDER BY k
) TO 'notes.csv' (FORMAT csv, DELIMITER '|', HEADER false);

SELECT *
FROM read_csv('notes.csv', skip = 1)
ORDER BY id;
