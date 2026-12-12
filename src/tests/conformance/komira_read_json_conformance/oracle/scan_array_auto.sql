-- scan_array_auto.tsv: rows_array.json read with the default format, which sees the leading '[' and reads an array.
COPY (
SELECT * FROM read_json('rows_array.json')
) TO 'scan_array_auto.tsv' (FORMAT csv, DELIMITER E'\t', HEADER true);
