# How do I compute several aggregates at once with named outputs?

List the aggregates in one `SELECT` and name each with `AS`; add `GROUP BY` for one row per group.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync(
  "orders.csv",
  "order_id,customer,region,amount\n" +
    "1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n6,Cy,north,60\n",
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

// Every aggregate is a select item, and AS names its output column.
await print(await s.sql(
  "SELECT count(*) AS orders, sum(amount) AS revenue," +
    " min(amount) AS smallest, max(amount) AS largest," +
    " count(DISTINCT customer) AS customers FROM read_csv('orders.csv')",
));

// The same per group: the key columns, then the named aggregates.
await print(await s.sql(
  "SELECT region, count(*) AS orders, sum(amount) AS revenue, max(amount) AS largest" +
    " FROM read_csv('orders.csv') GROUP BY region ORDER BY region",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
orders	revenue	smallest	largest	customers
6	655	45	200	3
region	orders	revenue	largest
east	2	165	120
north	2	260	200
west	2	230	150
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `count(*)`, `sum`, `min`, `max`, `avg` and `count(DISTINCT ...)` can sit side by side in one `SELECT`, each named by its `AS`, and each name is a column of the `Table` `toArrow()` gives; with `GROUP BY`, the key columns come first and there is one row per group.
- `count`, `min` and `max` of an integer column are 64-bit integers, which a row gives as a `bigint`; `String` writes it without the `n`. `sum` is a `DECIMAL(38, 0)`, and `String` writes its value as its digits. A cast around an aggregate, `CAST(sum(x) AS BIGINT)`, is refused by name today.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- How do I count rows per group? (rank 35)
