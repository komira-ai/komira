# How do I join two tables on a key?

Write `JOIN ... ON` with the key in the condition: `FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c ON o.customer_id = c.customer_id` pairs each order with its customer, and `LEFT JOIN` keeps the orders that have none.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Orders 10-12 have a customer. Order 13 has none: customer 4 is not listed.
// Both files have a city column.
writeFileSync("customers.csv", "customer_id,name,city\n1,Ana,Oslo\n2,Bo,Lima\n3,Cy,Rome\n");
writeFileSync("orders.csv", "order_id,customer_id,amount,city\n10,1,120,Oslo\n11,2,80,Bergen\n12,1,45,Oslo\n13,4,200,Rome\n");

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

// JOIN ... ON keeps the rows that match. read_csv reads each file in the
// query itself.
await print(await s.sql(
  "SELECT o.order_id AS order_id, c.name AS name, o.amount AS amount" +
    " FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c" +
    " ON o.customer_id = c.customer_id ORDER BY o.order_id",
));

// LEFT JOIN keeps every order and gives NULL where no customer matches.
await print(await s.sql(
  "SELECT o.order_id AS order_id, c.name AS name" +
    " FROM read_csv('orders.csv') AS o LEFT JOIN read_csv('customers.csv') AS c" +
    " ON o.customer_id = c.customer_id ORDER BY o.order_id",
));

// A name both tables have is told apart by its table alias. Give each an
// output name of its own.
await print(await s.sql(
  "SELECT o.order_id AS order_id, o.city AS order_city, c.city AS customer_city" +
    " FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c" +
    " ON o.customer_id = c.customer_id ORDER BY o.order_id",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
order_id	name	amount
10	Ana	120
11	Bo	80
12	Ana	45
order_id	name
10	Ana
11	Bo
12	Ana
13	NULL
order_id	order_city	customer_city
10	Oslo	Oslo
11	Bergen	Lima
12	Oslo	Oslo
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('<file>')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `JOIN` is an inner join: order 13 has customer 4, who is not in `customers.csv`, so it is dropped. `LEFT JOIN` keeps it and gives NULL for the customer's columns, which `print` writes as `NULL`.
- A join gives rows in no promised order. Sort them with `ORDER BY`, using keys that leave no ties among the rows you print.
- A NULL key matches nothing in an `ON` equality.
- Both files have a `city` column. Name each as `o.city` and `c.city` and give each its own output name, as the last query does; the result of one query must not repeat a column name.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. Python prints the same values as `10` and `120`, and a Python float `7.0` would print as `7.0` where `String(7.0)` gives `7`; this example has no float.

## Related

- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
