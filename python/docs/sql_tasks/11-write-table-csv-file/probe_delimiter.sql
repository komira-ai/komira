COPY (SELECT 1 AS id, 'north' AS region) TO 'out.csv' (FORMAT csv, HEADER true, DELIMITER '|');
