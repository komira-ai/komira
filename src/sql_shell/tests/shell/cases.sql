-- The pinned DuckDB's answers and files for tests/test_shell.mojo (the
-- `:shell_oracle` target): each line runs the SQL the test hands the shell,
-- over the same rows, and writes DuckDB's answer (a TSV with a header, read
-- by komira_plan_harness's parse_duckdb_tsv) or the file DuckDB's COPY
-- writes, whose bytes the shell's file must equal.
--
-- sales.csv  g VARCHAR, v DOUBLE: a 1.5, b 2.25, a 3.0, c 0.5 (the test's
--            table `sales` is the shell's COPY of this file to Parquet)
-- plain.csv  k BIGINT: 3, 1, 2
CREATE VIEW sales AS SELECT * FROM read_csv('sales.csv');
COPY (SELECT g, v FROM sales WHERE v > 1 ORDER BY v DESC) TO 'filter.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
COPY (SELECT g, sum(v) AS total, count(*) AS n FROM sales GROUP BY g ORDER BY g) TO 'group.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
COPY (SELECT a.g, b.v FROM sales a JOIN sales b ON a.g = b.g ORDER BY a.g, b.v) TO 'self_join.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
COPY (SELECT k FROM read_csv('plain.csv') ORDER BY k) TO 'plain.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
COPY (SELECT count(*) AS n FROM sales) TO 'count.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
COPY (SELECT g, v FROM sales ORDER BY v) TO 'copy_rows.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
COPY (SELECT g, v FROM sales ORDER BY v) TO 'copy.csv';
COPY (SELECT g, v FROM sales ORDER BY v) TO 'copy.json';
COPY (SELECT 1 AS n, 'x' AS s UNION ALL SELECT 2, 'y' ORDER BY n) TO 'literals.csv';
