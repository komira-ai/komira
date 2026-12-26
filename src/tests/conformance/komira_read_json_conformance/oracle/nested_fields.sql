-- nested_fields.tsv: the fields of the struct u of nested.jsonl by s.field: a null struct, an absent struct and a missing field give NULL; score is DOUBLE as an integer and a float meet.
COPY (
SELECT id, u.name, u.age, u.score FROM read_json('nested.jsonl')
) TO 'nested_fields.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
