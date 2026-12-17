-- nested_types.tsv: the name and the type DuckDB's read_json gives each column of nested.jsonl.
COPY (
SELECT column_name, column_type FROM (DESCRIBE SELECT * FROM read_json('nested.jsonl'))
) TO 'nested_types.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
