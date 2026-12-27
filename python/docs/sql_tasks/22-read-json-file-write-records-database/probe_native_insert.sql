-- The form komira does not have yet: a statement that writes the rows of a
-- query into a database table, INSERT INTO ... SELECT (komira-ai/komira#2335).
-- The frame's to_sql writes a SQLite table today. It must fail with the line
-- of probe_native_insert.error.txt.
COPY (
  SELECT 1 AS id, 'ana' AS name
  UNION ALL SELECT 2, 'bo'
) TO 'events.jsonl' (FORMAT json);

INSERT INTO events_copy SELECT id, name FROM read_json('events.jsonl');
