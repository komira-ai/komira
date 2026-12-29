-- order: query
-- komira.cut(a, [-10, 0, 10], labels=['neg', 'pos']) over an int64 column: 0 is in the lower bin.
SELECT id, CASE WHEN a > -10 AND a <= 0 THEN 'neg' WHEN a > 0 AND a <= 10 THEN 'pos' END AS a FROM num ORDER BY id
