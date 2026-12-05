-- order: rows
SELECT k, split_part(s, ',', n) AS p FROM T
