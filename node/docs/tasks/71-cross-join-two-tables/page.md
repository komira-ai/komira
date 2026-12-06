# How do I cross join two tables?

In the SQL text, write `CROSS JOIN`, or a comma between the tables with no join condition: every row of one table is paired with every row of the other.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync("sizes.csv", "size\nS\nM\nL\n");
writeFileSync("colors.csv", "color,code\nred,1\nblue,2\n");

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

// CROSS JOIN pairs every row of one table with every row of the other, and
// takes no ON: 3 sizes and 2 colors give 6 rows.
await print(await s.sql(
  "SELECT s.size AS size, c.color AS color, c.code AS code" +
    " FROM read_csv('sizes.csv') AS s CROSS JOIN read_csv('colors.csv') AS c" +
    " ORDER BY size, color",
));

// A comma between the tables, with no join condition, is the same join.
await print(await s.sql(
  "SELECT count(*) AS n FROM read_csv('sizes.csv') AS s, read_csv('colors.csv') AS c",
));

// When one side is empty, so is the cross join: no color has code 5.
await print(await s.sql(
  "SELECT count(*) AS n FROM read_csv('sizes.csv') AS s" +
    " CROSS JOIN (SELECT color FROM read_csv('colors.csv') WHERE code = 5) AS c",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
size	color	code
L	blue	2
L	red	1
M	blue	2
M	red	1
S	blue	2
S	red	1
n
6
n
0
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('<file>')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also pairs the rows with the pandas-shaped `merge(how="cross")`; the TypeScript package has no frame API, so the example joins in SQL.
- The result has as many rows as the two tables multiplied: 3 sizes by 2 colors is 6 rows, and a side with no rows gives none. A cross join of two large tables is very large, so filter first, or ask whether a join on a key is what you want.
- A cross join takes no `ON` and no `USING`.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY`, with keys that leave no ties among the rows you print.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.

## Related

- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
