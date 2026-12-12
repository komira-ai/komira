-- quantile_cont in a subquery whose outer select computes on its results, as
-- the detect-outliers task example reads its quartiles.
SELECT CAST(q1 * 100 AS BIGINT) AS q1_x100, CAST(q3 * 100 AS BIGINT) AS q3_x100 FROM (SELECT quantile_cont(x, 0.25) AS q1, quantile_cont(x, 0.75) AS q3 FROM stat_groups) ORDER BY q1_x100 ASC NULLS LAST
