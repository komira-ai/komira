-- The Parquet file `typed_decimal.parquet` that the hive_types case of
-- cases.sql reads, written by the pinned DuckDB (the
-- `:copy_typed_decimal_input` build action) from tests/csv/typed.csv: id,
-- big (qty > 10, BOOLEAN), day (DATE), cost (price as DECIMAL(6,3), exact for
-- every price of the file) and name. komira's SQL does not cast a column to
-- DECIMAL, so the DECIMAL partition column comes from this file.
COPY (SELECT id, qty > 10 AS big, day, CAST(price AS DECIMAL(6, 3)) AS cost, name FROM read_csv('typed.csv') ORDER BY id) TO 'typed_decimal.parquet';
