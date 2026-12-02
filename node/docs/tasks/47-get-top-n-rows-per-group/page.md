# How do I get the top N rows per group?

Number the rows of each group with `ROW_NUMBER() OVER (PARTITION BY ... ORDER BY ...)` in the SQL text you pass to `s.sql(...)`, then keep the rows numbered up to N, in an outer query or with `QUALIFY`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Sales per rep, in three regions.
writeFileSync(
  "sales.csv",
  "region,rep,amount\neast,Ana,120\neast,Bo,80\neast,Cy,200\neast,Di,150\n" +
    "west,Ed,90\nwest,Flo,60\nwest,Gus,300\nnorth,Hal,50\n",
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

// Number the rows in each group with ROW_NUMBER, then keep numbers up to 2.
await print(await s.sql(
  "SELECT region, rep, amount FROM (" +
    " SELECT region, rep, amount," +
    " ROW_NUMBER() OVER (PARTITION BY region ORDER BY amount DESC) AS rn" +
    " FROM read_csv('sales.csv')) ranked" +
    " WHERE rn <= 2 ORDER BY region, amount DESC",
));

// The same rows with QUALIFY, which filters on the window's result without
// the subquery.
await print(await s.sql(
  "SELECT region, rep, amount FROM read_csv('sales.csv')" +
    " QUALIFY ROW_NUMBER() OVER (PARTITION BY region ORDER BY amount DESC) <= 2" +
    " ORDER BY region, amount DESC",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
region	rep	amount
east	Cy	200
east	Di	150
north	Hal	50
west	Gus	300
west	Ed	90
region	rep	amount
east	Cy	200
east	Di	150
north	Hal	50
west	Gus	300
west	Ed	90
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The pandas-shaped `groupby(...).rank(...)` of the Python example has no counterpart in this package, so the example shows only the SQL.
- `rn <= 2` keeps the first two rows of each group; a group with fewer rows (north) keeps what it has. Rows tied on every `ORDER BY` key are numbered in no promised order, in DuckDB too: add a key that tells them apart (`ORDER BY amount DESC, rep`) when the cut can fall inside a tie. `RANK()` in place of `ROW_NUMBER()` keeps every row tied within the first two places.
- The subquery needs an alias (`ranked` above). `QUALIFY` filters on a window function's result the way `HAVING` filters on an aggregate's, so the second query needs no subquery.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- How do I compute a running total per group? (rank 48)
- How do I rank rows within a group? (rank 49)
