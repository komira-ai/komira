-- order: rows
SELECT k, list_extract(string_split(s, ','), 2) AS p FROM T
