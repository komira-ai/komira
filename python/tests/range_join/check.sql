-- rows.json and types.json (answer.sql) must equal the committed answer,
-- expected.rows.json and expected.types.json, byte for byte; else the action
-- fails naming the file that differs.
SELECT error('range_join case: rows.json differs from the committed <case>.rows.json; regenerate it (README.md)')
WHERE (SELECT content FROM read_text('rows.json')) IS DISTINCT FROM (SELECT content FROM read_text('expected.rows.json'));
SELECT error('range_join case: types.json differs from the committed <case>.types.json; regenerate it (README.md)')
WHERE (SELECT content FROM read_text('types.json')) IS DISTINCT FROM (SELECT content FROM read_text('expected.types.json'));
