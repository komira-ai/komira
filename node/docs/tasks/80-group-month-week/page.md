# How do I group by month or week?

Cut the date down with `date_trunc('month', d)` or `date_trunc('week', d)` in the query, `GROUP BY` that and `ORDER BY` it, and write the date a row gives with `toISOString`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Orders with the day each was placed. A column of YYYY-MM-DD values is
// read as a date.
writeFileSync(
  "orders.csv",
  "order_id,order_date,amount\n" +
    "1,2026-09-08,10\n" +
    "2,2026-09-21,20\n" +
    "3,2026-09-24,5\n" +
    "4,2026-10-05,40\n" +
    "5,2026-10-07,15\n" +
    "6,2026-10-31,30\n" +
    "7,2026-11-01,25\n",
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

// date_trunc cuts a date down to the first day of its month, or to the
// Monday that starts its week; GROUP BY it counts each period and ORDER BY
// sorts the periods by date. A row gives a date as its milliseconds since
// the Unix epoch (UTC): toISOString writes it, and its first ten
// characters are the date.
for (const unit of ["month", "week"]) {
  const periods = await (await s.sql(
    `SELECT date_trunc('${unit}', order_date) AS start, count(*) AS n, sum(amount) AS total` +
      " FROM read_csv('orders.csv') GROUP BY 1 ORDER BY start",
  )).toArrow();
  console.log(`${unit}_start\tn\ttotal`);
  for (const row of periods) {
    const start = new Date(Number(row["start"])).toISOString().slice(0, 10);
    console.log(`${start}\t${String(row["n"])}\t${String(row["total"])}`);
  }
}

// The same months with the year and the month as two columns of their own.
await print(await s.sql(
  "SELECT year(order_date) AS year, month(order_date) AS month, count(*) AS n" +
    " FROM read_csv('orders.csv') GROUP BY year(order_date), month(order_date)" +
    " ORDER BY year, month",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
month_start	n	total
2026-09-01	3	35
2026-10-01	3	85
2026-11-01	1	25
week_start	n	total
2026-09-07	1	10
2026-09-21	2	25
2026-10-05	2	55
2026-10-26	2	55
year	month	n
2026	9	3
2026	10	3
2026	11	1
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `date_trunc('week', d)` is the Monday that starts `d`'s week (ISO weeks), and `date_trunc('month', d)` the first day of `d`'s month, so a week can fall in two months: Sunday 2026-11-01 counts in November's month and in the week of Monday 2026-10-26. The other units are `'day'`, `'quarter'` and `'year'`.
- `GROUP BY 1` groups by the first item of the `SELECT` list, the cut date. The unit is a string literal of the query, so the loop writes it into the text.
- `apache-arrow` gives a date as a `number`, its milliseconds since the Unix epoch at midnight UTC. `new Date(v).toISOString()` writes it in UTC, so the first ten characters are the date with no time zone in between; a method that reads local time, such as `getDate()` or `toLocaleDateString()`, can give the day before west of UTC.
- `count(*)` is a 64-bit integer, which a row gives as a `bigint`, and a `sum()` of an integer column is a `DECIMAL(38, 0)`; `String` writes both as their digits.
- A month or week with no rows has no row in the answer: komira does not fill gaps, so a period without orders is missing rather than 0 (filling the gaps is komira-ai/komira#2343).
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I resample a time series to daily, weekly or monthly?](../38-resample-time-series-daily-weekly-monthly/page.md) (rank 38)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I compute a rolling average?](../76-compute-rolling-average/page.md) (rank 76)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
