# How do I group by a column and sum another column?

Use `GROUP BY` on the column and `sum()` on the other: `SELECT region, sum(amount) FROM read_csv('orders.csv') GROUP BY region ORDER BY region`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync(
  "orders.csv",
  "order_id,region,amount\n1,east,120.5\n2,west,80.0\n3,east,45.25\n4,north,200.0\n5,west,150.5\n",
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

// GROUP BY the column, sum() the other, ORDER BY to fix the row order.
// The sum of a float column is a float.
await print(await s.sql(
  "SELECT region, sum(amount) AS total FROM read_csv('orders.csv')" +
    " GROUP BY region ORDER BY region",
));

// Several aggregates in one pass, each named.
await print(await s.sql(
  "SELECT region, count(*) AS orders, sum(amount) AS total, max(amount) AS largest" +
    " FROM read_csv('orders.csv') GROUP BY region ORDER BY region",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
region	total
east	165.75
north	200
west	230.5
region	orders	total	largest
east	2	165.75	120.5
north	1	200	200
west	2	230.5	150.5
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `GROUP BY` promises no row order, so both queries end in `ORDER BY region`, which leaves no ties because each region is one row.
- `String` writes a double without a trailing `.0`, so the region total 200.0 prints as `200`; 165.75 and 230.5 print as they are. Python prints the same double as `200.0`.
- `count(*)` is a 64-bit integer, which a row gives as a `bigint`, and `String` writes it without the `n`. `sum()` and `max()` of the float column `amount` are doubles.
- A `sum()` of an integer column is a `DECIMAL(38, 0)` (DuckDB's is a 128-bit integer, which Arrow has no type for), and `String` writes its value as its digits. A cast around an aggregate, `CAST(sum(x) AS BIGINT)`, is refused by name today.

## Related

- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
