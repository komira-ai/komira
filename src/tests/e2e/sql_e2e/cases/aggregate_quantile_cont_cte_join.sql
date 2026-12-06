-- quantile_cont in a CTE joined to the rows it summarises, the
-- interquartile-range rule of the detect-outliers task example.
WITH quartiles AS (SELECT quantile_cont(x, 0.25) AS q1, quantile_cont(x, 0.75) AS q3 FROM stat_groups) SELECT id, x FROM stat_groups, quartiles WHERE x < q1 - 0.5 * (q3 - q1) OR x > q3 + 0.5 * (q3 - q1) ORDER BY id ASC NULLS LAST
