-- order: rows
SELECT k, try_strptime(concat(s, ' 2028'), 'abc %Y') AS v FROM T
