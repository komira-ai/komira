-- One case: case.sql, a single SELECT, is run over the tables tables.sql
-- built and its answer written as answer.tsv (DuckDB's CSV writer: TAB between
-- cells, a header line). The SELECT carries its own ORDER BY.
SET VARIABLE case_sql = (SELECT content FROM read_text('case.sql'));
COPY (FROM query(getvariable('case_sql')))
    TO 'answer.tsv' (FORMAT csv, DELIMITER '\t', HEADER true);
