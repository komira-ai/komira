-- order: query
-- x // 2.0, x // -2.0, x % 2.0 and x % -2.0 over float64, and x // 0.0 and x % 0.0: inf, -inf or NaN as Python's float division gives them.
SELECT id, floor(x / 2.0) AS q2, floor(x / -2.0) AS qm2, x - 2.0 * floor(x / 2.0) AS r2, x - -2.0 * floor(x / -2.0) AS rm2, floor(x / 0.0) AS q0, CASE WHEN x IS NULL THEN NULL ELSE 'nan'::DOUBLE END AS r0 FROM num ORDER BY id
