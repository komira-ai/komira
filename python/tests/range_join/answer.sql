-- One case: case.sql, one SELECT over the tables of tables.sql, is run and
-- its answer written as two JSON files: rows.json, the rows as an array of
-- objects sorted by every column (ORDER BY ALL, NULLs last), and types.json,
-- each column's name and DuckDB type in the answer's column order.
SET VARIABLE case_sql = (SELECT content FROM read_text('case.sql'));
CREATE TABLE answer AS FROM query(getvariable('case_sql'));
COPY (FROM answer ORDER BY ALL) TO 'rows.json' (FORMAT json, ARRAY true);
COPY (SELECT column_name AS name, column_type AS type FROM (DESCRIBE answer)) TO 'types.json' (FORMAT json, ARRAY true);
