-- nested_filter.tsv: a filter on a struct field taken out in a subquery: a NULL struct and a NULL field are not above 25.
COPY (
SELECT id, name FROM (SELECT id, u.name AS name, u.age AS age FROM read_json('nested.jsonl')) WHERE age > 25
) TO 'nested_filter.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
