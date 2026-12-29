-- order: query
-- komira.cut(x, [0, 5, 10], labels=False): the bin's number from 0; a value outside every bin, the lowest edge included, is NULL.
SELECT id, CASE WHEN x > 0 AND x <= 5 THEN 0 WHEN x > 5 AND x <= 10 THEN 1 END AS x FROM num ORDER BY id
