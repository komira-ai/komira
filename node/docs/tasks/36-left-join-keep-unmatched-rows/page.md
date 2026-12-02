# How do I left join and keep unmatched rows?

Write `LEFT JOIN ... ON`: every row of the left table stays, and the right table's columns are NULL where nothing matched.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Bo has no order, and order 13 has customer 9, who is not listed.
writeFileSync("customers.csv", "customer_id,name\n1,Ana\n2,Bo\n3,Cy\n");
writeFileSync("orders.csv", "order_id,customer_id,amount\n10,1,120\n11,1,45\n12,3,200\n13,9,70\n");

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

// LEFT JOIN keeps every customer. Bo has no order, so Bo's order columns
// are NULL. Order 13 matches no customer, so it is left out.
await print(await s.sql(
  "SELECT c.name AS name, o.order_id AS order_id, o.amount AS amount" +
    " FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o" +
    " ON o.customer_id = c.customer_id ORDER BY c.name, o.order_id",
));

// Only the unmatched rows: the customers with no order.
await print(await s.sql(
  "SELECT c.name AS name" +
    " FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o" +
    " ON o.customer_id = c.customer_id WHERE o.order_id IS NULL ORDER BY c.name",
));

// count(o.order_id) skips NULLs, so a customer with no order counts 0.
// count(*) counts Bo's one row of NULLs as 1.
await print(await s.sql(
  "SELECT c.name AS name, count(o.order_id) AS n_orders, count(*) AS n_rows" +
    " FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o" +
    " ON o.customer_id = c.customer_id GROUP BY c.name ORDER BY c.name",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
name	order_id	amount
Ana	10	120
Ana	11	45
Bo	NULL	NULL
Cy	12	200
name
Bo
name	n_orders	n_rows
Ana	2	2
Bo	0	1
Cy	1	1
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('<file>')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also joins with the pandas-shaped `merge(..., how="left")`; the TypeScript package has no frame API, so the example joins in SQL.
- Order 13 belongs to customer 9, who is not in `customers.csv`: a left join drops right rows with no left match. `FULL JOIN` keeps the unmatched rows of both sides; `RIGHT JOIN` keeps every order but drops Bo.
- To find the unmatched rows, add `WHERE o.order_id IS NULL`, a column of the right table that is never NULL where a row matched. The test goes in `WHERE`, after the join; in `ON` it would only change which orders match.
- `count(o.order_id)` skips NULLs, so a customer with no order counts 0; `count(*)` counts the one row the left join gives Bo, so it answers 1.
- A NULL key matches nothing in an `ON` equality.
- A join gives rows in no promised order. Sort them with `ORDER BY`, using keys that leave no ties among the rows you print.
- Each query gives every column its own output name with `AS`; the output of one query must not repeat a column name.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A NULL comes back as `null`, which `print` writes as `NULL`.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
