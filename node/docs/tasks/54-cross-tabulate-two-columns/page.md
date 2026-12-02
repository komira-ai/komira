# How do I cross-tabulate two columns?

Count the rows per pair of values with `PIVOT (count(*) FOR priority IN ('high', 'low'))` in the SQL text, or with one `count(CASE WHEN ...)` per column; `GROUP BY` both columns gives the long form. The `PIVOT` statement that finds the columns in the data is not served yet.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// One row per ticket. No api ticket is high, and no data ticket is low.
writeFileSync("tickets.csv", "team,priority\nweb,high\nweb,low\nweb,high\napi,low\napi,low\ndata,high\n");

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

// PIVOT with count: one row per team, one column per listed priority. A pair
// that never occurs counts 0.
await print(await s.sql(
  "SELECT * FROM read_csv('tickets.csv') PIVOT (count(*) FOR priority IN ('high', 'low'))" +
    " ORDER BY team",
));

// The same table by hand, one count(CASE WHEN ...) per column, with each
// team's total beside it.
await print(await s.sql(
  "SELECT team," +
    " count(CASE WHEN priority = 'high' THEN 1 END) AS high," +
    " count(CASE WHEN priority = 'low' THEN 1 END) AS low," +
    " count(*) AS total" +
    " FROM read_csv('tickets.csv') GROUP BY team ORDER BY team",
));

// The long form: one row per pair that occurs.
await print(await s.sql(
  "SELECT team, priority, count(*) AS n FROM read_csv('tickets.csv')" +
    " GROUP BY team, priority ORDER BY team, priority",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
team	high	low
api	0	2
data	1	0
web	2	1
team	high	low	total
api	0	2	2
data	1	0	1
web	2	1	3
team	priority	n
api	low	2
data	high	1
web	high	2
web	low	1
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('tickets.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also counts with the pandas-shaped `groupby` and the polars-shaped `when/then/otherwise`; the TypeScript package has no frame API, so the example counts in SQL.
- `PIVOT (count(*) ...)` groups by every column it does not name, here `team`, and counts the rows of each pair. A pair that never occurs counts 0 (api has no `high`, data no `low`).
- `count(CASE WHEN ... THEN 1 END)` counts only the rows where the condition holds, because `CASE` without `ELSE` gives NULL and `count` skips NULL. `count(*)` beside them is each team's total.
- The values of the second column are written out in the query, after `IN` or in each `CASE`; a value not written adds no column. The long form lists only the pairs that occur, and needs no list.
- This form is partial: the `PIVOT` statement, `PIVOT read_csv('tickets.csv') ON priority USING count(*)`, whose new columns are the values found in the data, is refused by name today (komira-ai/komira#2606). `probe_pivot_statement.ts` beside this page tries it and must fail with the line in `probe_pivot_statement.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- `toArrow()` gives an `apache-arrow` `Table`. `count()` is a 64-bit integer, which a row gives as a `bigint`, and `String` writes it without the `n`.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
