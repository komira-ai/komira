# How do I rank rows within a group?

Use `RANK()`, `DENSE_RANK()` or `ROW_NUMBER()` with `OVER (PARTITION BY group ORDER BY ...)` in the SQL text: each row gets its place within its group.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// ana and bo tie in north.
writeFileSync(
  "sales.csv",
  "rep,region,amount\nana,north,100\nbo,north,100\ncy,north,70\ndi,south,90\ned,south,40\n",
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

// Window functions over a partition. RANK leaves a gap after a tie,
// DENSE_RANK does not, ROW_NUMBER numbers the rows without ties, so rep
// breaks the tie to make its numbers fixed.
await print(await s.sql(
  "SELECT region, rep, amount," +
    " RANK() OVER (PARTITION BY region ORDER BY amount DESC) AS rnk," +
    " DENSE_RANK() OVER (PARTITION BY region ORDER BY amount DESC) AS dense," +
    " ROW_NUMBER() OVER (PARTITION BY region ORDER BY amount DESC, rep) AS rn" +
    " FROM read_csv('sales.csv') ORDER BY region, rn",
));

// Without PARTITION BY, one ranking over every row.
await print(await s.sql(
  "SELECT rep, region, amount, RANK() OVER (ORDER BY amount DESC) AS overall" +
    " FROM read_csv('sales.csv') ORDER BY overall, rep",
));

// Keep the best rank of each region: the rank is computed in a subquery and
// filtered in the outer WHERE. Both north reps tie at rank 1.
await print(await s.sql(
  "SELECT region, rep, amount FROM (SELECT region, rep, amount," +
    " RANK() OVER (PARTITION BY region ORDER BY amount DESC) AS rnk" +
    " FROM read_csv('sales.csv')) AS ranked WHERE rnk = 1 ORDER BY region, rep",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
region	rep	amount	rnk	dense	rn
north	ana	100	1	1	1
north	bo	100	1	1	2
north	cy	70	3	2	3
south	di	90	1	1	1
south	ed	40	2	2	2
rep	region	amount	overall
ana	north	100	1
bo	north	100	1
di	south	90	3
cy	north	70	4
ed	south	40	5
region	rep	amount
north	ana	100
north	bo	100
south	di	90
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also ranks with the pandas-shaped `groupby(...).rank()`; the TypeScript package has no frame API, so the example ranks in SQL.
- `RANK` gives tied rows the same rank and skips the ranks after them (1, 1, 3); `DENSE_RANK` does not skip (1, 1, 2); `ROW_NUMBER` gives every row its own number. Rows that tie in the window's `ORDER BY` get their row numbers in no promised order, so add a tie-breaker to it, as `ORDER BY amount DESC, rep` does.
- `ORDER BY amount DESC` inside `OVER` ranks the largest value first. It does not sort the result: the query's own `ORDER BY` does.
- Without `PARTITION BY`, the window is every row, and the rank is over the whole table: `di` is third overall but first in `south`.
- A window function cannot sit in `WHERE`, which runs before it. To keep only some ranks, compute the rank in a subquery and filter it in the outer `WHERE`, as the third query does: rank 1 keeps both north reps, since they tie.
- A named window (`OVER w` with a `WINDOW` clause) is refused: write the window inline in each `OVER (...)`.
- `toArrow()` gives an `apache-arrow` `Table`. A rank is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.

## Related

- How do I get the top N rows per group? (rank 47)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
