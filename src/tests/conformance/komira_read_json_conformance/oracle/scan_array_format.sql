-- scan_array_format.tsv: every row and column of rows_array.json read with format='array'; the same rows as scan_all.
COPY (
SELECT * FROM read_json('rows_array.json', format='array')
) TO 'scan_array_format.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
