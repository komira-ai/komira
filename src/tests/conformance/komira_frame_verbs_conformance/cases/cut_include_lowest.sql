-- order: query
-- komira.cut(x, [0, 5, 10], labels=False, include_lowest=True): the first bin keeps its lowest edge.
SELECT id, CASE WHEN x >= 0 AND x <= 5 THEN 0 WHEN x > 5 AND x <= 10 THEN 1 END AS x FROM num ORDER BY id
