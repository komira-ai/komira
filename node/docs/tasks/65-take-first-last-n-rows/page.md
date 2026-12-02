# How do I take the first or last N rows?

Sort with `ORDER BY` and keep N rows with `LIMIT N` in the SQL text; for the last N, sort the other way. For a `Table` already in hand, `slice(begin, end)` keeps rows by position.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync("scores.csv", "id,name,score\n1,Ana,72\n2,Bo,95\n3,Cy,60\n4,Di,88\n5,Ed,79\n6,Flo,91\n");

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

// The first N: sort, then LIMIT N. Here the three best scores.
await print(await s.sql("SELECT * FROM read_csv('scores.csv') ORDER BY score DESC LIMIT 3"));

// The last N: sort the other way, then LIMIT N; they come out last first.
await print(await s.sql("SELECT * FROM read_csv('scores.csv') ORDER BY id DESC LIMIT 2"));

// The last N in their own order: the same query as a subquery, sorted back.
await print(await s.sql(
  "SELECT * FROM (SELECT * FROM read_csv('scores.csv') ORDER BY id DESC LIMIT 2) ORDER BY id",
));

// A Table already in hand: slice(begin, end) keeps the rows from begin up to
// end by position, and slice(begin) the rows from begin to the last.
const table = await (await s.sql("SELECT id, name FROM read_csv('scores.csv') ORDER BY id")).toArrow();
for (const row of table.slice(0, 2)) {
  console.log(`head ${String(row["id"])} ${String(row["name"])}`);
}
for (const row of table.slice(table.numRows - 2)) {
  console.log(`tail ${String(row["id"])} ${String(row["name"])}`);
}

// A slice past the end keeps the rows there are.
console.log(`slice(0, 100): ${table.slice(0, 100).numRows} rows`);

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	name	score
2	Bo	95
6	Flo	91
4	Di	88
id	name	score
6	Flo	91
5	Ed	79
id	name	score
5	Ed	79
6	Flo	91
head 1 Ana
head 2 Bo
tail 5 Ed
tail 6 Flo
slice(0, 100): 6 rows
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('scores.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also takes rows with the pandas-shaped `head` and `tail` and the polars-shaped `head`; the TypeScript package has no frame API, so the example does it in SQL, and with `slice` on the `Table` it read.
- A table has no row order of its own, so "first" and "last" mean first and last by a sort. A `LIMIT` with no `ORDER BY` keeps some N rows, not promised to be the same on every run.
- The last N are the first N of the reversed sort, so `ORDER BY id DESC LIMIT 2` answers them last first; the third query puts that in a subquery and sorts it back.
- `slice` works on rows already read: `slice(0, 2)` keeps the first two, and `slice(table.numRows - 2)` the last two. A slice that runs past the end keeps the rows there are. To read only N rows of a large file, let `LIMIT` do it, so the other rows are never read into memory.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows that tie on the sort key at the cut come out in no promised order: add a column to break the ties (`ORDER BY score DESC, id`).

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I get the top N rows per group?](../47-get-top-n-rows-per-group/page.md) (rank 47)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
