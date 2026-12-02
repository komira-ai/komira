-- The input file, made by COPY over a query of literal rows: one row per
-- ticket. No api ticket is high, and no data ticket is low.
COPY (
  SELECT 'web' AS team, 'high' AS priority
  UNION ALL SELECT 'web', 'low'
  UNION ALL SELECT 'web', 'high'
  UNION ALL SELECT 'api', 'low'
  UNION ALL SELECT 'api', 'low'
  UNION ALL SELECT 'data', 'high'
) TO 'tickets.csv' (FORMAT csv, HEADER true);

-- PIVOT with count: one row per team, one column per listed priority. A pair
-- that never occurs counts 0.
SELECT *
FROM read_csv('tickets.csv') PIVOT (count(*) FOR priority IN ('high', 'low'))
ORDER BY team;

-- The same table by hand, one count(CASE WHEN ...) per column, with each
-- team's total beside it.
SELECT team,
  count(CASE WHEN priority = 'high' THEN 1 END) AS high,
  count(CASE WHEN priority = 'low' THEN 1 END) AS low,
  count(*) AS total
FROM read_csv('tickets.csv')
GROUP BY team
ORDER BY team;

-- The long form: one row per pair that occurs.
SELECT team, priority, count(*) AS n
FROM read_csv('tickets.csv')
GROUP BY team, priority
ORDER BY team, priority;
