# How do I detect outliers?

Flag the values far from the mean with a z-score in the SQL text: join every row to one row of statistics and keep the rows more than a chosen number of standard deviations away. Round the z-score in TypeScript, with `toFixed`, when printing. Or flag the values outside the quartile fences with the interquartile-range rule, whose quartiles come from `quantile_cont`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Ten order totals; two of them are far from the rest.
const totals = [10, 12, 11, 13, 12, 11, 10, 95, 12, -40];
writeFileSync("orders.csv", "id,total\n" + totals.map((t, i) => `${i + 1},${t}\n`).join(""));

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

// The mean and the population standard deviation, stddev_pop, as one row to
// join every row to.
const stats =
  "WITH stats AS (SELECT avg(total) AS mean, stddev_pop(total) AS sd FROM read_csv('orders.csv'))";

// The quartiles, from quantile_cont, as one row to join every row to.
const quartiles =
  "WITH quartiles AS (SELECT quantile_cont(total, 0.25) AS q1, quantile_cont(total, 0.75) AS q3" +
  " FROM read_csv('orders.csv'))";

const s = new Session();

// A z-score rule: flag a value more than 1.5 standard deviations from the
// mean. The z-score is a DOUBLE, which a row gives as a number, and
// toFixed(2) writes it with two decimals.
const flagged = await (await s.sql(
  stats + " SELECT id, total, (total - mean) / sd AS z FROM read_csv('orders.csv'), stats" +
    " WHERE abs(total - mean) > 1.5 * sd ORDER BY id",
)).toArrow();
console.log("id\ttotal\tz");
for (const row of flagged) {
  const id: unknown = row["id"];
  const total: unknown = row["total"];
  const z: unknown = row["z"];
  console.log(`${String(id)}\t${String(total)}\t${Number(z).toFixed(2)}`);
}

// The same rule with a cut-off of 3: no value is that far, so the result
// has its column names and no row.
await print(await s.sql(
  stats + " SELECT id, total FROM read_csv('orders.csv'), stats" +
    " WHERE abs(total - mean) > 3 * sd ORDER BY id",
));

// The interquartile-range rule: flag a value below Q1 - 1.5 * IQR or above
// Q3 + 1.5 * IQR, where the IQR is Q3 - Q1. The quartiles are doubles, which
// toFixed(2) writes with two decimals.
for (const row of await (await s.sql(quartiles + " SELECT q1, q3 FROM quartiles")).toArrow()) {
  const q1: unknown = row["q1"];
  const q3: unknown = row["q3"];
  console.log(`q1=${Number(q1).toFixed(2)} q3=${Number(q3).toFixed(2)}`);
}
await print(await s.sql(
  quartiles + " SELECT id, total FROM read_csv('orders.csv'), quartiles" +
    " WHERE total < q1 - 1.5 * (q3 - q1) OR total > q3 + 1.5 * (q3 - q1) ORDER BY id",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	total	z
8	95	2.60
10	-40	-1.77
id	total
q1=10.25 q3=12.00
id	total
8	95
10	-40
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example's z-score statistics come from SQL too, and its quartiles from the pandas-shaped `Series.quantile`; the TypeScript package has no frame API, so here both come from SQL.
- The `stats` query is one row, the mean and the standard deviation, and `FROM read_csv('orders.csv'), stats` puts it beside every row. The first query keeps the rows more than 1.5 standard deviations from the mean; the sample is small, so the cut-off is 1.5, where a common choice on larger data is 3. The second query uses 3 and finds no row, so it prints its column names alone.
- `stddev_pop` is the population standard deviation, as in the Python example; `stddev_samp` (also `stddev`) is the sample one.
- The interquartile-range rule flags a value below Q1 - 1.5 * IQR or above Q3 + 1.5 * IQR. `quantile_cont(total, 0.25)` and `quantile_cont(total, 0.75)` are the quartiles by linear interpolation, as pandas' `quantile` gives them; a `quartiles` query of one row puts them beside every row, as `stats` does the mean. Q1 is 10.25 and Q3 is 12, so the fences are 7.625 and 14.625.
- The z-score and the quartiles are `DOUBLE`s, which a row gives as a `number`, and `toFixed(2)` writes each with two decimals, as the Python example formats the z-score with `:.2f`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV, and `count(*)`, is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- The mean is itself pulled by the outliers, so a large outlier can hide a smaller one; the quartiles are not, so the interquartile-range rule is the steadier of the two. Either is a first look, not a verdict.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
