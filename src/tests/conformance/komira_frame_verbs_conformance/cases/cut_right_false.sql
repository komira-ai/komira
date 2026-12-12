-- order: query
-- komira.cut(x, [0, 5, 10], labels=['a', 'b'], right=False): bins closed on the left; 10 is outside, NULL.
SELECT id, CASE WHEN x >= 0 AND x < 5 THEN 'a' WHEN x >= 5 AND x < 10 THEN 'b' END AS x FROM num ORDER BY id
