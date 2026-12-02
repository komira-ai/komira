# How do I parse strings into dates?

`read_csv` reads ISO text (`2026-09-15`) as a date; for any other format, parse the text in TypeScript, write it in ISO form, and read that file. `CAST` and `strptime` do not parse text in SQL yet.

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

// ISO text (YYYY-MM-DD) is read as a date by read_csv itself.
writeFileSync("orders.csv", "id,shipped\n1,2026-09-15\n2,2026-10-01\n3,2026-12-31\n");
const types = await (await s.sql("SELECT shipped FROM read_csv('orders.csv')")).toArrow();
console.log(String(types.schema.fields[0]?.type));
await print(await s.sql(
  "SELECT id, year(shipped) AS year, month(shipped) AS month, day(shipped) AS day," +
    " date_diff('day', DATE '2026-09-01', shipped) AS days" +
    " FROM read_csv('orders.csv') WHERE shipped >= DATE '2026-10-01' ORDER BY id",
));

// Any other format: parse the text in TypeScript, write it in ISO form, and
// read_csv reads it as a date. A value that does not match throws here,
// before komira sees it.
const us = ["09/15/2026", "10/20/2026", "12/31/2026"];
const iso = us.map((text) => {
  const m = /^(\d{2})\/(\d{2})\/(\d{4})$/.exec(text);
  if (m === null) {
    throw new RangeError(`not MM/DD/YYYY: ${text}`);
  }
  return `${m[3]}-${m[1]}-${m[2]}`;
});
writeFileSync("us_orders.csv", "id,shipped\n" + iso.map((d, i) => `${i + 1},${d}\n`).join(""));
await print(await s.sql(
  "SELECT id, year(shipped) AS year, month(shipped) AS month, day(shipped) AS day" +
    " FROM read_csv('us_orders.csv') WHERE shipped < DATE '2026-12-01' ORDER BY id",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
Date32<DAY>
id	year	month	day	days
2	2026	10	1	30
3	2026	12	31	121
id	year	month	day
1	2026	9	15
2	2026	10	20
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- This form is partial: komira's SQL cannot yet turn text into a date inside a query. `CAST(<text> AS DATE)` and `strptime` are refused by name (komira-ai/komira#2366); `probe_cast_date.ts` and `probe_strptime.ts` beside this page try both and must throw the lines of their `.error.txt` files. The day one runs, this page's check goes red, and the page and the catalogue status change with it.
- The CSV files are read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `read_csv` types a column of `YYYY-MM-DD` values as a date (`Date32<DAY>` in `apache-arrow`), so `year`, `month`, `day`, `date_diff` and comparisons with `DATE '...'` work on it with no parsing step.
- The other format is parsed with a regular expression, which throws on a value that does not match `MM/DD/YYYY`, so a bad row is found before komira sees it. The parts are written back in ISO order, which `read_csv` reads as a date.
- The example prints the parts of each date, which are integers, rather than the date values themselves.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)
