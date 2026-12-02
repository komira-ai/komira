-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS id, 'ana@shop.example' AS contact
  UNION ALL SELECT 2, 'bo@mail.example'
  UNION ALL SELECT 3, 'no email'
  UNION ALL SELECT 4, 'cy@shop.example'
) TO 'contacts.csv' (FORMAT csv, HEADER true);

-- regexp_extract(text, pattern, group) returns the text of one capture
-- group, and an empty string where the pattern does not match (row 3).
SELECT id,
  regexp_extract(contact, '^([a-z]+)@', 1) AS name,
  regexp_extract(contact, '@([a-z.]+)', 1) AS domain,
  contact
FROM read_csv('contacts.csv')
ORDER BY id;

-- Group 0 is the whole match. regexp_matches keeps the rows that match.
SELECT id, regexp_extract(contact, '[a-z]+@shop', 0) AS matched
FROM read_csv('contacts.csv')
WHERE regexp_matches(contact, '@shop[.]')
ORDER BY id;
