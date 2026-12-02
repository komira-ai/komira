# How do I join many tables in one query?

Add one `JOIN ... ON` per extra table, each on a key of a table already in the query: `FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c ON o.customer_id = c.customer_id JOIN ...`.

<!-- include example.sql -->
```sql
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
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
Count
3
Count
2
Count
2
order_id	name	product	region	qty
1	Ana	pen	north	2
2	Bo	ink	south	1
3	Ana	ink	north	3
4	Cy	pen	north	1
region	product	units
north	ink	3
north	pen	3
south	ink	1
```

To run the statements:

1. Save them as `example.sql` in an empty folder.
2. Python: run `pip install komira`, save the lines below as `run_sql.py` in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (the lines use top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save the lines below as `run_sql.ts`, and run `node run_sql.ts` there.

<!-- include run_sql.py -->
```python
import komira

with komira.Session() as s:
    for statement in filter(str.strip, open("example.sql").read().split(";\n")):
        table = s.sql(statement).to_arrow()
        print("\t".join(table.column_names))
        for row in table.to_pylist():
            print("\t".join("NULL" if v is None else str(v) for v in row.values()))
```

<!-- include run_sql.ts -->
```typescript
import { readFileSync } from "node:fs";
import { Session } from "@komira-ai/komira";

const s = new Session();
for (const statement of readFileSync("example.sql", "utf8").split(";\n").filter((q) => q.trim())) {
  const table = await (await s.sql(statement)).toArrow();
  const names = table.schema.fields.map((f) => f.name);
  console.log(names.join("\t"));
  for (const row of table) {
    console.log(names.map((n) => { const v: unknown = row[n]; return v == null ? "NULL" : String(v); }).join("\t"));
  }
}
s.close();
```

## Notes

- The four input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (4, 3, 2 and 2).
- The CSV files are read in the query, with `read_csv('<file>')`, each under a short name (`AS o`) that the `ON` conditions use.
- Every `JOIN` after the first names a table already in the query, so the tables can form a chain (orders, customers, regions) or a star (orders with customers and products). Qualify a column that two tables share, as `o.customer_id`. A column name only one table has needs no qualifier, so the `SELECT` lists above name none.
- The joined rows are one table for the rest of the query: the second query groups them and sums `qty`, as it would over a single file.
- An inner `JOIN` keeps a row only when its key finds a match in the next table, and a NULL key matches nothing. To keep the rows with no match, use `LEFT JOIN` for that table.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- A join promises no row order, so both queries end in `ORDER BY`.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I cross join two tables?](../71-cross-join-two-tables/page.md) (rank 71)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
