-- order: rows
SELECT k, list_element(string_split(s, ','), 2) AS p FROM T
