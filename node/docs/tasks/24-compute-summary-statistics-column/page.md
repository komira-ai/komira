# How do I compute summary statistics of a column?

Aggregate the column in one `SELECT`: `count`, `count(DISTINCT ...)`, `min`, `max`, `sum` and `avg`. The median, the quartiles, the standard deviation and the variance are frame methods, and the TypeScript package has no frame API yet.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A column with a missing value (an empty cell): the statistics skip it.
writeFileSync("prices.csv", "item,price\na,10\nb,20\nc,20\nd,30\ne,51\nf,\n");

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

// One row of aggregates over the column.
await print(await s.sql(
  "SELECT count(*) AS rows, count(price) AS n, count(DISTINCT price) AS distinct_n," +
    " min(price) AS lo, max(price) AS hi, sum(price) AS total, avg(price) AS mean" +
    " FROM read_csv('prices.csv')",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
rows	n	distinct_n	lo	hi	total	mean
6	5	4	10	51	131	26.2
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- This form is partial: the median, the quartiles, the standard deviation and the variance of a column are frame methods (`median()`, `quantile(q)`, `std()` and `var()` in the Python example), and the TypeScript package has no frame API yet, so they are not shown here.
- The CSV file is read in the query, with `read_csv('prices.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- A missing value (an empty cell of the file) is skipped by every statistic: `count(*)` counts the 6 rows, `count(price)` the 5 values.
- `count`, `min` and `max` of an integer column are 64-bit integers, which a row gives as a `bigint`; `String` writes it without the `n`. `sum` is a `DECIMAL(38, 0)` (DuckDB's is a 128-bit integer, which Arrow has no type for), and `String` writes its value as its digits. `avg` is a double: `String` writes 26.2 as it is, and a whole mean without a trailing `.0`, where Python prints `26.0`.

## Related

- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I get the distinct values of a column?](../63-get-distinct-values-column/page.md) (rank 63)
