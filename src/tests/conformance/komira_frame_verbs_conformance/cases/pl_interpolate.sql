-- order: query
-- Expr.interpolate() of a float and an int column: NULL before the first value and after the last, as polars leaves them.
WITH w AS (
    SELECT id, v::DOUBLE AS v, row_number() OVER (ORDER BY id) AS pos FROM seq
), m AS (
    SELECT id, v, pos,
        last_value(v IGNORE NULLS) OVER (ORDER BY id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS pv,
        last_value(CASE WHEN v IS NOT NULL THEN pos END IGNORE NULLS) OVER (ORDER BY id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS pp,
        first_value(v IGNORE NULLS) OVER (ORDER BY id ROWS BETWEEN CURRENT ROW AND UNBOUNDED FOLLOWING) AS nv,
        first_value(CASE WHEN v IS NOT NULL THEN pos END IGNORE NULLS) OVER (ORDER BY id ROWS BETWEEN CURRENT ROW AND UNBOUNDED FOLLOWING) AS np
    FROM w
)
SELECT id, CASE WHEN v IS NOT NULL THEN v WHEN pv IS NULL THEN NULL WHEN nv IS NULL THEN NULL
    ELSE pv + (nv - pv) * (pos - pp) / (np - pp) END AS v
FROM m ORDER BY id
