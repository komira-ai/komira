-- The form komira does not have yet: skip the lines above the header of a
-- CSV, with read_csv's skip option as DuckDB spells it
-- (komira-ai/komira#2365). The file's first line is a note: DELIMITER '|'
-- writes each line's one cell as it is, commas and all.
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

SELECT * FROM read_csv('notes.csv', skip = 1);
