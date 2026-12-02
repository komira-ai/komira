# How do I resample a time series to daily, weekly or monthly?

`date_trunc('day' | 'week' | 'month', <date>)` in the SQL text cuts each date down to the start of its bucket; `GROUP BY` that bucket and aggregate, once per unit.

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

writeFileSync(
  "sales.csv",
  "sold_on,amount\n" +
    "2026-10-01,10.5\n" +
    "2026-10-01,4.5\n" +
    "2026-10-02,20.0\n" +
    "2026-10-05,7.5\n" +
    "2026-10-07,8.5\n" +
    "2026-10-31,4.0\n" +
    "2026-11-02,6.5\n" +
    "2026-11-03,9.5\n",
);

// date_trunc cuts each date down to the start of its day, week (Monday) or
// month; GROUP BY the bucket sums each one. The outer query prints the
// bucket's parts and ORDER BY sorts the buckets by date.
for (const unit of ["day", "week", "month"]) {
  console.log(unit);
  await print(await s.sql(
    "SELECT year(bucket) AS year, month(bucket) AS month, day(bucket) AS day, total, n FROM (" +
      " SELECT bucket, sum(amount) AS total, count(*) AS n FROM (" +
      `  SELECT date_trunc('${unit}', sold_on) AS bucket, amount FROM read_csv('sales.csv')` +
      " ) GROUP BY bucket" +
      ") ORDER BY bucket",
  ));
}

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
day
year	month	day	total	n
2026	10	1	15	2
2026	10	2	20	1
2026	10	5	7.5	1
2026	10	7	8.5	1
2026	10	31	4	1
2026	11	2	6.5	1
2026	11	3	9.5	1
week
year	month	day	total	n
2026	9	28	35	3
2026	10	5	16	2
2026	10	26	4	1
2026	11	2	16	2
month
year	month	day	total	n
2026	10	1	55	6
2026	11	1	16	2
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `date_trunc('week', ...)` starts the week on Monday: 2026-10-01 and 2026-10-02 fall in the week of 2026-09-28. The other units are `'day'`, `'month'`, `'quarter'` and `'year'`. The unit is a string literal of the query, so the loop writes it into the text.
- The example prints the bucket's parts, `year`, `month` and `day`, which are integers, rather than the date value itself.
- `amount` is a float column, so `sum` is a float: `String` writes `15` where Python writes `15.0`, and `7.5` as it is. Every sum here is exact in binary.
- A bucket with no rows has no row in the answer: komira does not fill gaps, so a day, week or month without sales is missing rather than 0 (filling the gaps is komira-ai/komira#2343).
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I group by month or week?](../80-group-month-week/page.md) (rank 80)
- How do I fill gaps in a time series so every date is present? (rank 81)
- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
