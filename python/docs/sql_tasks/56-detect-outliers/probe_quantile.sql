SELECT quantile_cont(total, 0.25) AS q1 FROM (SELECT 10 AS total UNION ALL SELECT 95) AS orders;
