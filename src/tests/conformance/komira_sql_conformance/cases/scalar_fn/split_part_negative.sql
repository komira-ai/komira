-- order: rows
SELECT k, split_part(s, ',', -1) AS p FROM T
