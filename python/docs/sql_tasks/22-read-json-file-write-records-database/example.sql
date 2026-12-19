-- The input file, made by COPY over a query of literal rows: FORMAT json
-- writes JSON Lines, one object per line. NULLIF(0, 0) is an integer NULL,
-- which COPY writes as null.
COPY (
  SELECT 1 AS id, 'ana' AS name, 'click' AS kind, 120 AS ms
  UNION ALL SELECT 2, 'bo', 'view', 40
  UNION ALL SELECT 3, 'ana', 'view', 75
  UNION ALL SELECT 4, 'cy', 'click', NULLIF(0, 0)
) TO 'events.jsonl' (FORMAT json);

-- The records as rows: a record that lacks a value reads as NULL.
SELECT id, name, kind, ms
FROM read_json('events.jsonl')
ORDER BY id;

-- The summary a later step would write to a table: one row per name.
SELECT name, count(*) AS events, max(ms) AS slowest
FROM read_json('events.jsonl')
GROUP BY name
ORDER BY name;
