-- nested_fields_array.tsv: the same fields read from nested.json, the array file of the same records.
COPY (
SELECT id, u.name, u.age, u.score FROM read_json('nested.json')
) TO 'nested_fields_array.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
