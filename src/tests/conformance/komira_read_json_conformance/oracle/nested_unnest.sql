-- nested_unnest.tsv: unnest(u) beside another column: one column per struct field, named by the field.
COPY (
SELECT id, unnest(u) FROM read_json('nested.jsonl')
) TO 'nested_unnest.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
