-- The input file, made by COPY over a query of literal rows: -1 and -99 are
-- placeholders for a missing score, and N/A, n/a and - for a missing text.
COPY (
  SELECT 'Ana' AS name, 'Oslo' AS city, '555-0101' AS phone, 8 AS score
  UNION ALL SELECT 'Bo', 'N/A', 'n/a', -1
  UNION ALL SELECT 'Cy', 'Lima', '555-0103', 6
  UNION ALL SELECT 'Di', 'N/A', '-', -99
) TO 'contacts.csv' (FORMAT csv, HEADER true);

-- NULLIF(value, placeholder) is NULL where the value equals the placeholder.
SELECT name, NULLIF(score, -1) AS score
FROM read_csv('contacts.csv')
ORDER BY name;

-- Several placeholders at once: CASE WHEN ... IN (...) THEN NULL.
SELECT name, CASE WHEN score IN (-1, -99) THEN NULL ELSE score END AS score
FROM read_csv('contacts.csv')
ORDER BY name;

-- The NULLs are real: count, min and sum skip them, where min over the
-- placeholders finds -99.
SELECT count(*) AS n_rows,
  count(CASE WHEN score IN (-1, -99) THEN NULL ELSE score END) AS n_scores,
  min(score) AS min_raw,
  min(CASE WHEN score IN (-1, -99) THEN NULL ELSE score END) AS min_score,
  sum(CASE WHEN score IN (-1, -99) THEN NULL ELSE score END) AS total
FROM read_csv('contacts.csv');
