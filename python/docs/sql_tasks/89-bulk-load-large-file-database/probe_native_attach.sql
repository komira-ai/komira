-- The form komira does not have yet: a statement that attaches a database
-- file so that INSERT INTO ... SELECT can load rows into its table, ATTACH
-- ... (TYPE sqlite) (komira-ai/komira#2335). The frame's to_sql writes a
-- SQLite table today. It must fail with the line of
-- probe_native_attach.error.txt.
COPY (
  SELECT 1 AS id, 'north' AS region, 120 AS cents
  UNION ALL SELECT 2, 'south', 340
) TO 'sales.csv' (FORMAT csv, HEADER true);

ATTACH 'sales.db' AS db (TYPE sqlite);
