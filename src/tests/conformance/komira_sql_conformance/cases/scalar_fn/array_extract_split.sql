-- order: rows
SELECT k, array_extract(string_split(s, ','), 2) AS p FROM T
