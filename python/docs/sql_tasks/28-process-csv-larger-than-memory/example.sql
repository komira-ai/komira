-- A stand-in for a big file: 5000 sales rows, id,city,amount, made by COPY.
-- First the digits 0 to 9, from a query of literal rows.
COPY (
  SELECT 0 AS v UNION ALL SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 3
  UNION ALL SELECT 4 UNION ALL SELECT 5 UNION ALL SELECT 6
  UNION ALL SELECT 7 UNION ALL SELECT 8 UNION ALL SELECT 9
) TO 'digits.csv' (FORMAT csv, HEADER true);

-- Four copies of the digits crossed make the numbers 1 to 10000, and WHERE
-- keeps the first 5000.
COPY (
  SELECT id,
    CASE id % 3 WHEN 0 THEN 'Oslo' WHEN 1 THEN 'Lima' ELSE 'Pune' END AS city,
    id % 50 AS amount
  FROM (
    SELECT a.v * 1000 + b.v * 100 + c.v * 10 + d.v + 1 AS id
    FROM read_csv('digits.csv') AS a CROSS JOIN read_csv('digits.csv') AS b
      CROSS JOIN read_csv('digits.csv') AS c CROSS JOIN read_csv('digits.csv') AS d
  ) AS n
  WHERE id <= 5000
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- Every query reads the file: the filter and the group-by run in the
-- engine, and only the small answer comes back.
SELECT city, count(*) AS n, sum(amount) AS total
FROM read_csv('sales.csv')
WHERE amount >= 10
GROUP BY city
ORDER BY city;

-- The rows a later step would read, counted and summed in the query
-- instead of brought back.
SELECT count(*) AS rows_seen, sum(amount) AS amount_sum
FROM read_csv('sales.csv')
WHERE amount >= 40;
