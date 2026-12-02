# How do I count rows per group?

Write `count(*)` with `GROUP BY` the key: one row per group, with the number of its rows.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Order 6 has no amount: its field is empty, which reads as NULL.
writeFileSync(
  "orders.csv",
  "order_id,customer,region,amount\n1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n6,Di,east,\n",
);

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

// count(*) counts the rows of each GROUP BY key. Sort by the count, and
// break its ties by the key.
await print(await s.sql(
  "SELECT region, count(*) AS orders FROM read_csv('orders.csv')" +
    " GROUP BY region ORDER BY orders DESC, region",
));

// The two biggest groups: LIMIT after the sort.
await print(await s.sql(
  "SELECT region, count(*) AS orders FROM read_csv('orders.csv')" +
    " GROUP BY region ORDER BY orders DESC, region LIMIT 2",
));

// Two keys: one row per pair that occurs.
await print(await s.sql(
  "SELECT region, customer, count(*) AS orders FROM read_csv('orders.csv')" +
    " GROUP BY region, customer ORDER BY region, customer",
));

// count(amount) counts the values that are not NULL; count(*) counts rows.
await print(await s.sql(
  "SELECT region, count(*) AS orders, count(amount) AS with_amount FROM read_csv('orders.csv')" +
    " GROUP BY region ORDER BY region",
));

// HAVING keeps the groups whose count passes a test.
await print(await s.sql(
  "SELECT region, count(*) AS orders FROM read_csv('orders.csv')" +
    " GROUP BY region HAVING count(*) > 1 ORDER BY region",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
region	orders
east	3
west	2
north	1
region	orders
east	3
west	2
region	customer	orders
east	Ana	2
east	Di	1
north	Cy	1
west	Bo	2
region	orders	with_amount
east	3	2
north	1	1
west	2	2
region	orders
east	3
west	2
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. Order 6's empty `amount` field reads as NULL.
- The Python example also counts with the pandas-shaped `groupby(...).size()` and the polars-shaped `group_by(...).len()`; the TypeScript package has no frame API, so the example counts in SQL.
- `count(*)` counts rows; `count(amount)` counts the values of `amount` that are not NULL, so order 6, which has no amount, counts in the first and not in the second.
- `GROUP BY` takes several keys, `GROUP BY region, customer`, and gives one row per pair that occurs in the data; a pair that never occurs has no row.
- `HAVING` filters the groups after they are counted, where `WHERE` filters the rows before.
- A grouped query gives its rows in no promised order. Sort them with `ORDER BY`, by the count to rank the groups, and add the key to break ties, as `ORDER BY orders DESC, region` does; `LIMIT` after it keeps the biggest groups.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `count` answers a 64-bit integer too.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
