# How do I compare each row with the previous row (lag, lead, change)?

`lag(sales) OVER (ORDER BY t)` reads the previous row's value and `lead(sales) OVER (ORDER BY t)` the next one's, so `sales - lag(sales) OVER (ORDER BY t)` is the change from the previous row.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Daily sales, one row per step t.
writeFileSync("sales.csv", "t,sales\n1,10\n2,13\n3,13\n4,9\n");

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

// lag looks at the previous row in the window's order, lead at the next
// one; both read NULL where there is no such row. The change from the
// previous row is the value minus its lag.
await print(await s.sql(
  "SELECT t, sales, lag(sales) OVER (ORDER BY t) AS prev, lead(sales) OVER (ORDER BY t) AS nxt," +
    " sales - lag(sales) OVER (ORDER BY t) AS change FROM read_csv('sales.csv') ORDER BY t",
));

// The change as a whole percent of the previous value (round() gives a
// DOUBLE, which the cast makes an integer), and the direction as a word.
await print(await s.sql(
  "SELECT t, sales, CAST(round((sales - prev) * 100.0 / prev) AS BIGINT) AS pct," +
    " CASE WHEN prev IS NULL THEN 'first' WHEN sales > prev THEN 'up'" +
    " WHEN sales < prev THEN 'down' ELSE 'same' END AS direction" +
    " FROM (SELECT t, sales, lag(sales) OVER (ORDER BY t) AS prev FROM read_csv('sales.csv')) AS steps" +
    " ORDER BY t",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
t	sales	prev	nxt	change
1	10	NULL	13	NULL
2	13	10	13	3
3	13	13	9	0
4	9	13	NULL	-4
t	sales	pct	direction
1	10	NULL	first
2	13	30	up
3	13	0	same
4	9	-31	down
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. The Python example also shows the pandas-shaped `shift`, `diff` and `pct_change`; the TypeScript package has no frame API, so the change and the percent here are SQL.
- `lag(x)` is the value of `x` one row back in the window's order, and `lead(x)` one row ahead. The first row has no previous row and the last no next one, so they read NULL there, and so does the change.
- A window function can sit inside an expression: `sales - lag(sales) OVER (ORDER BY t)` is the change in one `SELECT` item. Add `PARTITION BY k` to the `OVER` clause to compare within each group, so the first row of every group has no previous row.
- The second query takes the lag once, in a subquery, and the outer query names it `prev`. `(sales - prev) * 100.0 / prev` is the change as a percent of the previous value; `round` and the cast to `BIGINT` make it a whole percent (-30.8 is -31), and NULL stays NULL.
- The `CASE` writes the direction as a word. A `CASE` over text needs its `ELSE` today (one with no `ELSE` is refused by name), so `same` is the `ELSE`, and the first row, whose `prev` is NULL, has its own `WHEN`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so both queries end in `ORDER BY`.

## Related

- [How do I compute a rolling average?](../76-compute-rolling-average/page.md) (rank 76)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
