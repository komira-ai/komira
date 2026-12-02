# How do I find rows in A that are not in B (anti-join)?

Keep the rows of A with no match in B: in the SQL text, `WHERE NOT EXISTS (SELECT 1 FROM b WHERE b.k = a.k)`, or `a ANTI JOIN b ON b.k = a.k`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Ana has two orders and Cy one; Bo and Di have none. Order 13 names
// customer 9, who is not listed, and order 14 has no customer: an empty
// field reads as NULL.
writeFileSync("customers.csv", "id,name\n1,Ana\n2,Bo\n3,Cy\n4,Di\n");
writeFileSync("orders.csv", "order_id,customer_id\n10,1\n11,1\n12,3\n13,9\n14,\n");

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

// NOT EXISTS keeps the customers that have no order.
await print(await s.sql(
  "SELECT c.id AS id, c.name AS name FROM read_csv('customers.csv') AS c" +
    " WHERE NOT EXISTS (SELECT 1 FROM read_csv('orders.csv') AS o WHERE o.customer_id = c.id)" +
    " ORDER BY id",
));

// ANTI JOIN says the same in FROM: each customer with no matching order,
// once, with none of the orders' columns.
await print(await s.sql(
  "SELECT c.id AS id, c.name AS name" +
    " FROM read_csv('customers.csv') AS c ANTI JOIN read_csv('orders.csv') AS o" +
    " ON o.customer_id = c.id ORDER BY id",
));

// A LEFT JOIN, kept where no order matched.
await print(await s.sql(
  "SELECT c.id AS id, c.name AS name" +
    " FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o" +
    " ON o.customer_id = c.id WHERE o.order_id IS NULL ORDER BY id",
));

// NOT IN gives no row here: order 14's customer_id is NULL, and
// x NOT IN (a list that holds a NULL) is never true.
await print(await s.sql(
  "SELECT c.id AS id, c.name AS name FROM read_csv('customers.csv') AS c" +
    " WHERE c.id NOT IN (SELECT customer_id FROM read_csv('orders.csv')) ORDER BY id",
));

// Leave the NULLs out of the list, and NOT IN finds Bo and Di.
await print(await s.sql(
  "SELECT c.id AS id, c.name AS name FROM read_csv('customers.csv') AS c" +
    " WHERE c.id NOT IN (SELECT customer_id FROM read_csv('orders.csv')" +
    " WHERE customer_id IS NOT NULL) ORDER BY id",
));

// The other way round: the orders whose customer is not listed. Order 14's
// NULL matches no customer, so it is kept too.
await print(await s.sql(
  "SELECT o.order_id AS order_id, o.customer_id AS customer_id FROM read_csv('orders.csv') AS o" +
    " WHERE NOT EXISTS (SELECT 1 FROM read_csv('customers.csv') AS c WHERE c.id = o.customer_id)" +
    " ORDER BY order_id",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	name
2	Bo
4	Di
id	name
2	Bo
4	Di
id	name
2	Bo
4	Di
id	name
id	name
2	Bo
4	Di
order_id	customer_id
13	9
14	NULL
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('<file>')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also shows the pandas-shaped `~isin` and the polars-shaped `join(how="anti")`; the TypeScript package has no frame API, so the example writes the anti join in SQL, where `ANTI JOIN` is the form of `how="anti"`.
- An anti join returns only A's columns, and a row of A once however many rows of B match it: Ana has two orders and is in no result.
- `NOT EXISTS`, `ANTI JOIN` and `LEFT JOIN ... WHERE o.order_id IS NULL` give the same rows. The left join tests a column of B that is never NULL where a row matched, and the test goes in `WHERE`, after the join.
- `NOT IN (SELECT ...)` is the spelling that surprises: when the list holds a NULL, `x NOT IN` the list is never true, so the fourth query answers no row. Leave the NULLs out of the list, as the fifth query does, or use `NOT EXISTS`, which a NULL in B never empties.
- A NULL key matches nothing, so a row of A whose key is NULL is kept by `NOT EXISTS`: order 14, whose empty `customer_id` field reads as NULL, is among the orders whose customer is not listed.
- An anti join has a direction: the customers with no order (Bo and Di) are not the orders with no customer (13 and 14).
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A NULL comes back as `null`, which `print` writes as `NULL`.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I compare two datasets and show the differences?](../70-compare-two-datasets-show-differences/page.md) (rank 70)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
