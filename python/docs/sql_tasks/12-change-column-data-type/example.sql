-- The input file, made by COPY over a query of literal rows. Every value
-- is a whole number: tenths is a length in tenths of a metre.
COPY (
  SELECT 1 AS id, 25 AS tenths, 3 AS qty
  UNION ALL SELECT 2, 35, 4
  UNION ALL SELECT 3, 100, 5
) TO 'items.csv' (FORMAT csv, HEADER true);

-- CAST(x AS type) and x::type change a column's type. An integer goes to
-- text with VARCHAR and to another integer width with INTEGER or BIGINT.
SELECT CAST(id AS VARCHAR) AS id_text, qty::BIGINT AS qty_big, CAST(qty AS INTEGER) AS qty_int
FROM read_csv('items.csv')
ORDER BY id;

-- A number goes through DOUBLE and back to BIGINT: the cast to BIGINT
-- rounds a half to the even integer, so 2.5 gives 2 and 3.5 gives 4.
SELECT id, CAST(CAST(tenths AS DOUBLE) / 10 AS BIGINT) AS metres
FROM read_csv('items.csv')
ORDER BY id;
