-- order: query
-- komira.cut(x, [-inf, 0, 5, inf], labels=[...]): bins closed on the right, an edge value in the bin below; NULL stays NULL.
SELECT id, CASE WHEN x > '-inf'::DOUBLE AND x <= 0 THEN 'neg' WHEN x > 0 AND x <= 5 THEN 'low' WHEN x > 5 AND x <= 'inf'::DOUBLE THEN 'high' END AS x FROM num ORDER BY id
