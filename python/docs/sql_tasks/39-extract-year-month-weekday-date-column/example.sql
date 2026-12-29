-- The input file, made by COPY over a query of literal rows: the dates are
-- text in ISO form, which read_csv reads as a date.
COPY (
  SELECT 1 AS id, '2026-10-01' AS d
  UNION ALL SELECT 2, '2026-10-03'
  UNION ALL SELECT 3, '2026-11-15'
  UNION ALL SELECT 4, '2026-12-25'
) TO 'days.csv' (FORMAT csv, HEADER true);

-- year(), month() and day() read the parts of a date. isodow() counts
-- Monday as 1 and Sunday as 7; dayofweek() counts Sunday as 0.
SELECT id, year(d) AS year, month(d) AS month, day(d) AS day,
  isodow(d) AS isodow, dayofweek(d) AS dayofweek
FROM read_csv('days.csv')
ORDER BY id;

-- dayname() and monthname() give the weekday and the month as an English
-- name.
SELECT id, dayname(d) AS dayname, monthname(d) AS monthname
FROM read_csv('days.csv')
ORDER BY id;

-- The parts are ordinary values: here, each row labelled, and the rows
-- that fall on a weekend.
SELECT id, CASE WHEN isodow(d) >= 6 THEN 'weekend' ELSE 'weekday' END AS kind
FROM read_csv('days.csv')
ORDER BY id;

SELECT id
FROM read_csv('days.csv')
WHERE isodow(d) >= 6
ORDER BY id;
