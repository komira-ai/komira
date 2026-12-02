# How do I count the rows of a table?

Run `SELECT count(*)` in the SQL text; `count(column)` counts the rows where that column is not NULL. For a result already in hand, its `Table`'s `numRows` is how many rows it holds.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Item 3 has no score: its field is empty, which reads as NULL.
writeFileSync("items.csv", "id,region,score\n1,east,9\n2,west,7\n3,east,\n4,north,5\n5,west,8\n");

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

// count(*) counts rows; count(column) counts the rows where it is not NULL.
await print(await s.sql("SELECT count(*) AS n, count(score) AS scored FROM read_csv('items.csv')"));

// Per group: GROUP BY and count(*), sorted by the key.
await print(await s.sql(
  "SELECT region, count(*) AS n FROM read_csv('items.csv') GROUP BY region ORDER BY region",
));

// The rows that pass a filter: no row passes, and the count is one row, 0.
await print(await s.sql("SELECT count(*) AS n FROM read_csv('items.csv') WHERE score > 100"));

// A result already in hand: its Table's numRows is how many rows it holds.
const east = await (await s.sql("SELECT id FROM read_csv('items.csv') WHERE region = 'east'")).toArrow();
console.log(`east rows: ${east.numRows}`);

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
n	scored
5	4
region	n
east	2
north	1
west	2
n
0
east rows: 2
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('items.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. Item 3's empty `score` field reads as NULL.
- The Python example also counts with the pandas-shaped `agg(n=(column, "size"))` and the polars-shaped `select(len())`; the TypeScript package has no frame API, so the example counts in SQL.
- `count(*)` counts every row; `count(score)` skips the rows where `score` is NULL, so the two differ when a column has gaps: 5 and 4 here.
- A count with no `GROUP BY` is always one row. When no row passes the `WHERE`, that row holds 0, never NULL and never no row.
- `numRows` counts the rows a `Table` already holds, so the query reads them all into memory first. To count the rows of a file, let `count(*)` do it, which gives back one row.
- `count` answers a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `numRows` is a `number`.
- Rows come back in no promised order unless the query sorts them, so the grouped query ends in `ORDER BY`.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I get the distinct values of a column?](../63-get-distinct-values-column/page.md) (rank 63)
