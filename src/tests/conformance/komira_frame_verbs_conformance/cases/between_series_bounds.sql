-- order: query
-- s.between(other column, 6): a bound may be a column; a NULL bound gives NULL.
SELECT id, a BETWEEN b AND 6 AS a FROM num ORDER BY id
