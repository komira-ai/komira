-- order: rows
SELECT k, string_split(s, ',')[-1] AS p FROM T
