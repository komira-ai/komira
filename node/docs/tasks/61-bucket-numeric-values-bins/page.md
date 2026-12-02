# How do I bucket numeric values into bins?

Label each range with `CASE WHEN ... THEN ... ELSE ... END` in the SQL text, or subtract the remainder (`score - score % 20`) to get bins of equal width, and count the rows of each bin with `GROUP BY`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync("scores.csv", "id,score\n1,95\n2,72\n3,58\n4,88\n5,41\n6,79\n7,100\n");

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

// CASE WHEN gives each range a label. It takes the first branch that holds,
// so the highest range comes first.
await print(await s.sql(
  "SELECT id, CASE WHEN score >= 90 THEN 'A' WHEN score >= 70 THEN 'B' ELSE 'C' END AS grade" +
    " FROM read_csv('scores.csv') ORDER BY id",
));

// Bins of equal width, here 20: score minus its remainder is the bin's start.
await print(await s.sql(
  "SELECT lo, count(*) AS n FROM (SELECT score - score % 20 AS lo FROM read_csv('scores.csv')) AS b" +
    " GROUP BY lo ORDER BY lo",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	grade
1	A
2	B
3	C
4	B
5	C
6	B
7	A
lo	n
40	2
60	2
80	2
100	1
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('scores.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also bins with the polars-shaped `when(...).then(...).otherwise(...)`; the TypeScript package has no frame API, so the example bins in SQL.
- `CASE WHEN` tests its branches in order and takes the first that holds, so write the highest range first. A row that matches none takes the `ELSE` value, or NULL without an `ELSE`; a NULL score matches no `>=` test.
- `score - score % 20` keeps an integer an integer: 95 gives 80, and 100 gives 100, a bin of its own. `/` on two integers answers a `DOUBLE`, which a row gives as a `number`, so `String` writes `80` for `80.0`.
- A bin that no row falls in has no row in the `GROUP BY` result.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `count` answers a 64-bit integer too.

## Related

- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
