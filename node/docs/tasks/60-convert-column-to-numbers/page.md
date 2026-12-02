# How do I convert a column to numbers, turning bad values into null?

In the SQL text, keep each value that matches a number's pattern (`regexp_full_match`) and an empty string for the rest, write the result to a file with `COPY`, and read that file back: `read_csv` reads the column as numbers, with NULL in the empty fields. SQL's `TRY_CAST`, which would do it in one query, is not served yet.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// count and level hold text that is not a number, and sensor d has empty
// fields.
writeFileSync("readings.csv", "sensor,count,level\na,12,12.5\nb,oops,n/a\nc,7,7\nd,,\ne,3,3.25\n");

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

// The columns read as text.
await print(await s.sql("SELECT sensor, count, level FROM read_csv('readings.csv') ORDER BY sensor"));

// Keep a value only where it reads as a number, an empty field where it
// does not, and write the result to a new file.
await s.sql(
  "COPY (SELECT sensor," +
    " CASE WHEN regexp_full_match(count, '[+-]?[0-9]+') THEN count ELSE '' END AS count," +
    " CASE WHEN regexp_full_match(level, '[+-]?[0-9]+(\\.[0-9]+)?') THEN level ELSE '' END AS level" +
    " FROM read_csv('readings.csv')) TO 'numbers.csv' (FORMAT csv, HEADER true)",
);

// The new file reads count as integers and level as doubles, NULL in the
// empty fields.
await print(await s.sql("SELECT sensor, count, level FROM read_csv('numbers.csv') ORDER BY sensor"));

// The converted columns are numbers, so they aggregate: NULLs are skipped.
// The mean, a double, is written with two decimals.
const totals = await (await s.sql(
  "SELECT sum(count) AS count_sum, avg(level) AS level_mean FROM read_csv('numbers.csv')",
)).toArrow();
for (const row of totals) {
  const sum: unknown = row["count_sum"];
  const mean: unknown = row["level_mean"];
  console.log(`${String(sum)} ${Number(mean).toFixed(2)}`);
}

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
sensor	count	level
a	12	12.5
b	oops	n/a
c	7	7
d	NULL	NULL
e	3	3.25
sensor	count	level
a	12	12.5
b	NULL	NULL
c	7	7
d	NULL	NULL
e	3	3.25
22 7.58
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- This form is partial: it converts plain integer and decimal spellings, through a file, and leaves the one-query conversion and DuckDB's other number spellings (such as `1e3`) undone. SQL `TRY_CAST`, which turns text that is not a number into NULL, is refused by name today, and so is `CAST` from text to a number (komira-ai/komira#2402). `probe_try_cast.ts` beside this page tries `TRY_CAST` and must fail with the line in `probe_try_cast.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- The Python example converts with the polars-shaped `cast("int64", strict=False)`; the TypeScript package has no frame API, so the example converts in SQL. The CSV file is read in the query, with `read_csv('readings.csv')`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The example converts through a file: the `CASE` keeps the text of a value that matches the pattern and writes an empty string for the rest, and `read_csv` infers the new file's `count` as a 64-bit integer and its `level` as a `DOUBLE`, an empty field as NULL. The `CASE` needs its `ELSE ''`: a `CASE` over text with no `ELSE` is refused by name today. In the TypeScript string the pattern's `\.` is written `\\.`.
- The patterns take an optional sign, digits and, for `level`, an optional point with digits. Widen them if your data spells numbers another way, such as `1e3` or ` 7` with a space.
- `sql()` runs the statement when it is called, so the `COPY` has written `numbers.csv` once its promise settles, and its result need not be read.
- `sum` and `avg` skip the NULLs. A `DOUBLE` value is a `number`, which `String` writes as `7` for `7.0`; the mean is written with `toFixed(2)`. A 64-bit integer is a `bigint`, which `String` writes without the `n`.
- Rows come back in no promised order unless the query sorts them, so the queries that return several rows end in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- How do I replace specific values such as 'N/A' with null? (rank 55)
- How do I validate data: nulls, uniqueness, ranges? (rank 59)
