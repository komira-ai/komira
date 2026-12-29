-- The four input files, made by COPY over a query of literal rows: orders
-- point at customers and products, customers at regions.
COPY (
  SELECT 1 AS order_id, 1 AS customer_id, 10 AS product_id, 2 AS qty
  UNION ALL SELECT 2, 2, 11, 1
  UNION ALL SELECT 3, 1, 11, 3
  UNION ALL SELECT 4, 3, 10, 1
) TO 'orders.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 1 AS customer_id, 'Ana' AS name, 100 AS region_id
  UNION ALL SELECT 2, 'Bo', 200
  UNION ALL SELECT 3, 'Cy', 100
) TO 'customers.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 10 AS product_id, 'pen' AS product
  UNION ALL SELECT 11, 'ink'
) TO 'products.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 100 AS region_id, 'north' AS region
  UNION ALL SELECT 200, 'south'
) TO 'regions.csv' (FORMAT csv, HEADER true);

-- One JOIN ... ON per extra table, each joined to a table already named.
-- read_csv reads each file in the query itself.
SELECT order_id, name, product, region, qty
FROM read_csv('orders.csv') AS o
  JOIN read_csv('customers.csv') AS c ON o.customer_id = c.customer_id
  JOIN read_csv('products.csv') AS p ON o.product_id = p.product_id
  JOIN read_csv('regions.csv') AS r ON c.region_id = r.region_id
ORDER BY order_id;

-- The joined rows are a table like any other: here, the units sold per
-- region and product.
SELECT region, product, sum(qty) AS units
FROM read_csv('orders.csv') AS o
  JOIN read_csv('customers.csv') AS c ON o.customer_id = c.customer_id
  JOIN read_csv('products.csv') AS p ON o.product_id = p.product_id
  JOIN read_csv('regions.csv') AS r ON c.region_id = r.region_id
GROUP BY region, product
ORDER BY region, product;
