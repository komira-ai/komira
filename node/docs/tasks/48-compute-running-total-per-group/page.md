# How do I compute a running total per group?

Use `SUM(...) OVER (PARTITION BY group ORDER BY ... ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)` in the SQL text: each row gets the sum of its group's rows up to and including it.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Sales per store and day, not in order. South sells twice on day 2, and
// north's day 4 has no amount: its field is empty, which reads as NULL.
writeFileSync(
  "sales.csv",
  "store,day,amount\nnorth,2,30\nsouth,1,5\nnorth,1,10\nsouth,2,15\nnorth,3,20\nsouth,2,25\nnorth,4,\n",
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

// One running total per store: the window adds each row to the rows before
// it in its partition. amount breaks the tie between south's two day-2 rows,
// so the order, and each running total, is fixed.
await print(await s.sql(
  "SELECT store, day, amount, SUM(amount) OVER (PARTITION BY store ORDER BY day, amount" +
    " ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running" +
    " FROM read_csv('sales.csv') ORDER BY store, day, amount",
));

// Without ROWS, the default frame takes rows with equal ORDER BY values as
// one step: both of south's day-2 rows get the total through day 2.
await print(await s.sql(
  "SELECT store, day, amount, SUM(amount) OVER (PARTITION BY store ORDER BY day) AS through_day" +
    " FROM read_csv('sales.csv') ORDER BY store, day, amount",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
store	day	amount	running
north	1	10	10
north	2	30	40
north	3	20	60
north	4	NULL	60
south	1	5	5
south	2	15	20
south	2	25	45
store	day	amount	through_day
north	1	10	10
north	2	30	40
north	3	20	60
north	4	NULL	60
south	1	5	5
south	2	15	45
south	2	25	45
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also takes the running total with the pandas-shaped `groupby(...).cumsum()`; the TypeScript package has no frame API, so the example does it in SQL.
- `PARTITION BY store` starts a new total for each store, and `ORDER BY` inside `OVER` sets the order the rows are added in. It does not sort the result: the query's own `ORDER BY` does.
- The frame `ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW` adds each row to the rows before it. Without `ROWS`, the default frame takes rows with equal `ORDER BY` values as one step, so both of south's day-2 rows get 45, the total through day 2.
- With `ROWS`, rows that tie in the window's `ORDER BY` are added in no promised order. Add a column that breaks the tie, as `ORDER BY day, amount` does, to fix each row's total.
- North's empty day-4 `amount` field reads as NULL, and `SUM` skips a NULL, so that row keeps the total through day 3, 60. The pandas-shaped `cumsum()` of the Python page leaves a missing value missing instead.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV, and a `SUM` window over it, is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.

## Related

- How do I get the top N rows per group? (rank 47)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
