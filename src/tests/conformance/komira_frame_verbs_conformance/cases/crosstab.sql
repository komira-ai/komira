-- order: query
-- komira.crosstab(df['region'], df['product']): the rows of each pair, 0 for a pair that never occurs; NULL keys left out.
SELECT region, count(*) FILTER (WHERE product = 'cap') AS cap, count(*) FILTER (WHERE product = 'ink') AS ink, count(*) FILTER (WHERE product = 'pen') AS pen FROM sales WHERE region IS NOT NULL AND product IS NOT NULL GROUP BY region ORDER BY region
