-- polars str.to_date over texts.
SELECT k, CAST(strptime(day, '%Y-%m-%d') AS DATE) AS day, CAST(strptime(us, '%m/%d/%Y') AS DATE) AS us
FROM texts ORDER BY k;
