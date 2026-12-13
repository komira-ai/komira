-- order: query
-- df.pivot(index='name', columns='quarter', values='score'): each cell's one value (a NULL value stays NULL), NULL where a name has no row for the quarter; a NULL name is a row of its own, last.
SELECT name, max(score) FILTER (WHERE quarter = 'q1') AS q1, max(score) FILTER (WHERE quarter = 'q2') AS q2, max(score) FILTER (WHERE quarter = 'q3') AS q3 FROM wide GROUP BY name ORDER BY name NULLS LAST
