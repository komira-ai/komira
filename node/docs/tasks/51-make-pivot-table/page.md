# How do I make a pivot table?

Use `PIVOT (sum(amount) FOR product IN ('pen', 'ink'))` in the SQL text: one column per listed value, one row per value of the other columns. A `CASE WHEN` per column does the same by hand. The `PIVOT` statement that finds the columns in the data is not served yet.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// south sells only caps, a product the pivots below do not list.
writeFileSync(
  "sales.csv",
  "region,product,amount\neast,pen,10\neast,ink,5\nwest,pen,7\nwest,pen,3\nnorth,ink,9\nsouth,cap,4\n",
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

// PIVOT: one column per listed product, one output row per region. A pair
// that never occurs is NULL.
await print(await s.sql(
  "SELECT * FROM read_csv('sales.csv') PIVOT (sum(amount) FOR product IN ('pen', 'ink'))" +
    " ORDER BY region",
));

// count instead of sum: a pair that never occurs counts 0.
await print(await s.sql(
  "SELECT * FROM read_csv('sales.csv') PIVOT (count(amount) FOR product IN ('pen', 'ink'))" +
    " ORDER BY region",
));

// The same table with one conditional sum per new column; ELSE 0 turns a
// missing pair into 0.
await print(await s.sql(
  "SELECT region," +
    " sum(CASE WHEN product = 'pen' THEN amount ELSE 0 END) AS pen," +
    " sum(CASE WHEN product = 'ink' THEN amount ELSE 0 END) AS ink" +
    " FROM read_csv('sales.csv') GROUP BY region ORDER BY region",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
region	pen	ink
east	10	5
north	NULL	9
south	NULL	NULL
west	10	NULL
region	pen	ink
east	1	1
north	0	1
south	0	0
west	2	0
region	pen	ink
east	10	5
north	0	9
south	0	0
west	10	0
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also pivots with the polars-shaped `when/then/otherwise`; the TypeScript package has no frame API, so the example pivots in SQL.
- `PIVOT` groups by every column it does not name: here `region`, since `product` is the `FOR` column and `amount` is inside the aggregate. Select the columns you want in a derived table first (`FROM (SELECT ...) PIVOT (...)`) to group by fewer.
- The new columns are the values listed after `IN`, named by them. A product that is not listed adds no column, and its rows still form their group: `south`, which sells only caps, has a row of NULLs.
- A pair that never occurs is NULL with `sum` (`north` has no `pen`), 0 with `count`, and 0 with the `CASE WHEN ... ELSE 0` form.
- `PIVOT` takes one aggregate; one with more is refused by name. Pivot each aggregate on its own and join the results.
- This form is partial: the `PIVOT` statement, `PIVOT read_csv('sales.csv') ON product USING sum(amount)`, whose new columns are the values found in the data, is refused by name today (komira-ai/komira#2606). `probe_pivot_statement.ts` beside this page tries it and must fail with the line in `probe_pivot_statement.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- `toArrow()` gives an `apache-arrow` `Table`. A `sum()` of an integer column is a `DECIMAL(38, 0)`, and `String` writes its value as its digits; `count()` is a 64-bit integer, which a row gives as a `bigint`, and `String` writes it without the `n`.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
