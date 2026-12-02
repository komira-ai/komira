-- The input file, made by COPY over a query of literal rows. ana and bo tie
-- in north.
COPY (
  SELECT 'ana' AS rep, 'north' AS region, 100 AS amount
  UNION ALL SELECT 'bo', 'north', 100
  UNION ALL SELECT 'cy', 'north', 70
  UNION ALL SELECT 'di', 'south', 90
  UNION ALL SELECT 'ed', 'south', 40
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- Window functions over a partition. RANK leaves a gap after a tie,
-- DENSE_RANK does not, ROW_NUMBER numbers the rows without ties, so rep
-- breaks the tie to make its numbers fixed.
SELECT region, rep, amount,
  RANK() OVER (PARTITION BY region ORDER BY amount DESC) AS rnk,
  DENSE_RANK() OVER (PARTITION BY region ORDER BY amount DESC) AS dense,
  ROW_NUMBER() OVER (PARTITION BY region ORDER BY amount DESC, rep) AS rn
FROM read_csv('sales.csv')
ORDER BY region, rn;

-- Without PARTITION BY, one ranking over every row.
SELECT rep, region, amount,
  RANK() OVER (ORDER BY amount DESC) AS overall
FROM read_csv('sales.csv')
ORDER BY overall, rep;

-- Keep the best rank of each region: the rank is computed in a subquery and
-- filtered in the outer WHERE. Both north reps tie at rank 1.
SELECT region, rep, amount
FROM (
  SELECT region, rep, amount,
    RANK() OVER (PARTITION BY region ORDER BY amount DESC) AS rnk
  FROM read_csv('sales.csv')
) AS ranked
WHERE rnk = 1
ORDER BY region, rep;
