-- scan_lines_format.tsv: rows.jsonl read with format='newline_delimited'; the same rows as scan_all.
COPY (
SELECT * FROM read_json('rows.jsonl', format='newline_delimited')
) TO 'scan_lines_format.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
