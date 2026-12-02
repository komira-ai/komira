# How do I join many tables in one query?

Add one `JOIN ... ON` per extra table, each on a key of a table already in the query: `FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c ON o.customer_id = c.customer_id JOIN ...`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Four small tables: orders point at customers and products, customers at
// regions.
writeFileSync("orders.csv", "order_id,customer_id,product_id,qty\n1,1,10,2\n2,2,11,1\n3,1,11,3\n4,3,10,1\n");
writeFileSync("customers.csv", "customer_id,name,region_id\n1,Ana,100\n2,Bo,200\n3,Cy,100\n");
writeFileSync("products.csv", "product_id,product\n10,pen\n11,ink\n");
writeFileSync("regions.csv", "region_id,region\n100,north\n200,south\n");

// Prints a result: a line of its column names, then a line per row, the
// values separated by a tab.
async function print(result: Result): Promise<void> {
  const table = await result.toArrow();
  const names = table.schema.fields.map((f) => f.name);
  console.log(names.join("\t"));
  for (const row of table) {
    console.log(names.map((n) => { const v: unknown = row[n]; return v == null ? "NULL" : String(v); }).join("\t"));
  }
}

const s = new Session();

// One JOIN ... ON per extra table, each joined to a table already named.
// read_csv reads each file in the query itself.
const joins =
  " FROM read_csv('orders.csv') AS o" +
  " JOIN read_csv('customers.csv') AS c ON o.customer_id = c.customer_id" +
  " JOIN read_csv('products.csv') AS p ON o.product_id = p.product_id" +
  " JOIN read_csv('regions.csv') AS r ON c.region_id = r.region_id";

await print(await s.sql("SELECT order_id, name, product, region, qty" + joins + " ORDER BY order_id"));

// The joined rows are a table like any other: here, the units sold per
// region and product.
await print(await s.sql(
  "SELECT region, product, sum(qty) AS units" + joins +
    " GROUP BY region, product ORDER BY region, product",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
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

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('<file>')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. The Python example also chains the pandas-shaped `merge`; the TypeScript package has no frame API, so both steps here are SQL.
- Every `JOIN` after the first names a table already in the query, so the tables can form a chain (orders, customers, regions) or a star (orders with customers and products). Qualify a column that two tables share, as `o.customer_id`. A column name only one table has needs no qualifier, so the `SELECT` lists above name none.
- The joined rows are one table for the rest of the query: the second query groups them and sums `qty`. The example keeps the joins in one string, `joins`, and both queries add to it.
- An inner `JOIN` keeps a row only when its key finds a match in the next table, and a NULL key matches nothing. To keep the rows with no match, use `LEFT JOIN` for that table.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV, and `sum` of one, is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- A join promises no row order, so both queries end in `ORDER BY`.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I cross join two tables?](../71-cross-join-two-tables/page.md) (rank 71)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
