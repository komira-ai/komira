# How do I add days to a date or take the difference between dates?

Take the difference in days with `date_diff('day', a, b)` and add days with `+ 7` or `+ INTERVAL '7' DAY`, both in SQL; `apache-arrow` gives each date as milliseconds.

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

const s = new Session();

// date_diff('day', a, b) is the number of days from a to b, as an integer, and
// order_date + 7 is the date a week on: a date plus a number of days stays a
// date.
const rows = await (await s.sql(
  "SELECT id, date_diff('day', order_date, ship_date) AS days, order_date + 7 AS week_on" +
    " FROM read_csv('orders.csv') ORDER BY id",
)).toArrow();

// A row gives a date as its milliseconds since the Unix epoch (UTC);
// toISOString writes it, and its first ten characters are the date.
console.log("id\tdays\tweek_on");
for (const row of rows) {
  const weekOn = new Date(Number(row["week_on"])).toISOString().slice(0, 10);
  console.log(`${String(row["id"])}\t${String(row["days"])}\t${weekOn}`);
}

// A shifted date column compares with another date column: the orders that
// shipped more than three days after they were placed.
const late = await (await s.sql(
  "SELECT id FROM read_csv('orders.csv') WHERE ship_date > order_date + INTERVAL '3' DAY ORDER BY id",
)).toArrow();
console.log("late");
for (const row of late) {
  console.log(String(row["id"]));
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
late
4
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- A date plus a number of days (`order_date + 7`) is a date, as in DuckDB, so a row gives it as milliseconds like any date. A date plus an `INTERVAL` (`order_date + INTERVAL '3' DAY`; the units day, week, month and year; or `date_add`) is a timestamp at midnight, as in DuckDB; compared with the date column `ship_date` it compares as that date at midnight, so the second query keeps only the orders that shipped on a later day than three days on.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. `read_csv` reads a column whose every value is `YYYY-MM-DD` as a date.
- `date_diff('day', a, b)` counts the day boundaries crossed from `a` to `b`, so it is negative when `b` is before `a`, and it counts across a month's or a year's end: 2028-02-27 to 2028-03-01 is 3 days in a leap year. It answers a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- `apache-arrow` gives a date as a `number`, its milliseconds since the Unix epoch, midnight UTC. `toISOString` writes UTC, so the date a week on is written with no time zone in between.
- The interval's count must be a constant: `INTERVAL (n) DAY` with a column for the count is refused by name, as is a date plus an integer column.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77)
- How do I group by month or week? (rank 80)
