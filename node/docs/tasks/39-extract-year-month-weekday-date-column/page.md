# How do I extract year, month and weekday from a date column?

`year(d)`, `month(d)` and `isodow(d)` (Monday is 1, Sunday 7) in the SQL text read the parts of a date column; map the number to a weekday name in TypeScript, since SQL `dayname` is not available yet.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

writeFileSync("days.csv", "id,d\n1,2026-10-01\n2,2026-10-03\n3,2026-11-15\n4,2026-12-25\n");

// year(), month() and day() read the parts of a date. isodow() counts
// Monday as 1 and Sunday as 7; dayofweek() counts Sunday as 0.
await print(await s.sql(
  "SELECT id, year(d) AS year, month(d) AS month, day(d) AS day," +
    " isodow(d) AS isodow, dayofweek(d) AS dayofweek" +
    " FROM read_csv('days.csv') ORDER BY id",
));

// The weekday as a name: komira's SQL has no dayname() yet, so map the
// isodow number to a name in TypeScript.
const NAMES = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"];
const table = await (await s.sql("SELECT id, isodow(d) AS isodow FROM read_csv('days.csv') ORDER BY id")).toArrow();
console.log("id\tname");
for (const row of table) {
  console.log(`${String(row["id"])}\t${NAMES[Number(row["isodow"]) - 1] ?? "NULL"}`);
}

// The parts are ordinary values: here, the rows that fall on a weekend.
await print(await s.sql("SELECT id FROM read_csv('days.csv') WHERE isodow(d) >= 6 ORDER BY id"));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	year	month	day	isodow	dayofweek
1	2026	10	1	4	4
2	2026	10	3	6	6
3	2026	11	15	7	0
4	2026	12	25	5	5
id	name
1	Thursday
2	Saturday
3	Sunday
4	Friday
id
2
3
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- This form is partial: komira's SQL cannot yet give the weekday as a name. `dayname()` and `monthname()` are refused by name (komira-ai/komira#2393); `probe_dayname.ts` beside this page tries `dayname` and must throw the line of `probe_dayname.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it. Until then the example maps `isodow` to a name with an array in TypeScript.
- The CSV file is read in the query, with `read_csv('days.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- A CSV column whose every value is `YYYY-MM-DD` is read as a date, so no conversion is needed first.
- The weekday number depends on the spelling: `isodow` counts Monday as 1 and Sunday as 7, while `dayofweek` (also `weekday`) counts Sunday as 0 and Saturday as 6. JavaScript's `Date.prototype.getDay` counts as `dayofweek` does.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I resample a time series to daily, weekly or monthly?](../38-resample-time-series-daily-weekly-monthly/page.md) (rank 38)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)
