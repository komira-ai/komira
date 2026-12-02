# How do I add days to a date or take the difference between dates?

Take the difference in days with `date_diff('day', a, b)` in SQL, and add days to a date once its row is in TypeScript, where `apache-arrow` gives the date as milliseconds.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

// Orders with the day each was placed and the day it shipped. A column of
// YYYY-MM-DD values is read as a date.
writeFileSync(
  "orders.csv",
  "id,order_date,ship_date\n" +
    "1,2027-01-30,2027-02-02\n" +
    "2,2028-02-27,2028-03-01\n" +
    "3,2028-03-05,2028-03-05\n" +
    "4,2026-12-30,2027-01-03\n",
);

const DAY_MS = 24 * 60 * 60 * 1000;

const s = new Session();

// date_diff('day', a, b) is the number of days from a to b, as an integer.
const rows = await (await s.sql(
  "SELECT id, order_date, date_diff('day', order_date, ship_date) AS days" +
    " FROM read_csv('orders.csv') ORDER BY id",
)).toArrow();

// A row gives a date as its milliseconds since the Unix epoch (UTC), so a week
// on is 7 days of milliseconds later; toISOString writes it, and its first
// ten characters are the date.
console.log("id\tdays\tweek_on");
for (const row of rows) {
  const weekOn = new Date(Number(row["order_date"]) + 7 * DAY_MS).toISOString().slice(0, 10);
  console.log(`${String(row["id"])}\t${String(row["days"])}\t${weekOn}`);
}

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	days	week_on
1	3	2027-02-06
2	3	2028-03-05
3	0	2028-03-12
4	4	2027-01-06
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- This form is partial, as the Python one is: it takes the difference in SQL and adds the days in TypeScript, because SQL cannot add days to a date column yet. `order_date + INTERVAL '7' DAY` is refused by name today, because the interval is folded into a constant date when the query is bound (komira-ai/komira#2388). `probe_column_plus_interval.ts` beside this page tries it and must fail with the line in `probe_column_plus_interval.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. `read_csv` reads a column whose every value is `YYYY-MM-DD` as a date.
- `date_diff('day', a, b)` counts the day boundaries crossed from `a` to `b`, so it is negative when `b` is before `a`, and it counts across a month's or a year's end: 2028-02-27 to 2028-03-01 is 3 days in a leap year. It answers a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- `apache-arrow` gives a date as a `number`, its milliseconds since the Unix epoch, midnight UTC. Adding 7 days of milliseconds and writing the result with `toISOString`, which writes UTC, gives the date a week on with no time zone in between.
- In SQL, adding days works for a constant date: `DATE '2028-02-27' + INTERVAL '7' DAY` is folded to 2028-03-05 when the query is bound.
- Rows come back in no promised order unless the query sorts them, so the query ends in `ORDER BY`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77)
- [How do I group by month or week?](../80-group-month-week/page.md) (rank 80)
