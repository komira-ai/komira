# How do I filter rows by a date range?

Compare the date column with `DATE '...'` literals in the query's `WHERE` (`BETWEEN` keeps both ends; `>=` with `<` leaves the end out), and write the date a row gives with `toISOString`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

// An ISO date (YYYY-MM-DD) column is read as a date.
writeFileSync(
  "orders.csv",
  "id,item,order_date\n" +
    "1,pen,2026-09-01\n" +
    "2,ink,2026-09-03\n" +
    "3,pad,2026-09-05\n" +
    "4,pen,2026-09-07\n" +
    "5,cap,2026-09-10\n" +
    "6,ink,2026-09-12\n",
);

const s = new Session();

// Runs a query over orders.csv with the condition `where` and prints the
// condition, then the id, item and order_date of each row. A row gives a
// date as its milliseconds since the Unix epoch (UTC): toISOString writes
// it, and its first ten characters are the date.
async function filter(where: string): Promise<void> {
  const rows = await (await s.sql(
    `SELECT id, item, order_date FROM read_csv('orders.csv') WHERE ${where} ORDER BY id`,
  )).toArrow();
  console.log(where);
  console.log("id\titem\torder_date");
  for (const row of rows) {
    const day = new Date(Number(row["order_date"])).toISOString().slice(0, 10);
    console.log(`${String(row["id"])}\t${String(row["item"])}\t${day}`);
  }
}

// BETWEEN keeps both ends.
await filter("order_date BETWEEN DATE '2026-09-03' AND DATE '2026-09-07'");

// Half-open: from a date up to, not including, seven days later.
await filter("order_date >= DATE '2026-09-05' AND order_date < DATE '2026-09-05' + INTERVAL '7' DAY");

// A range that holds no date answers no row.
await filter("order_date BETWEEN DATE '2026-10-01' AND DATE '2026-10-31'");

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
order_date BETWEEN DATE '2026-09-03' AND DATE '2026-09-07'
id	item	order_date
2	ink	2026-09-03
3	pad	2026-09-05
4	pen	2026-09-07
order_date >= DATE '2026-09-05' AND order_date < DATE '2026-09-05' + INTERVAL '7' DAY
id	item	order_date
3	pad	2026-09-05
4	pen	2026-09-07
5	cap	2026-09-10
order_date BETWEEN DATE '2026-10-01' AND DATE '2026-10-31'
id	item	order_date
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `BETWEEN a AND b` means `>= a AND <= b`, so both ends are kept. The half-open form `>= start AND < next_start` has no end to get wrong when a range runs to the end of a day or a month.
- `DATE '2026-09-05' + INTERVAL '7' DAY` is worked out when the query is bound, so the date it starts from is a literal; a date column plus an interval is refused by name today (komira-ai/komira#2388, [rank 79](../79-add-days-date-take-difference-dates/page.md)).
- Compare with a `DATE '...'` literal, not a string: `order_date >= '2026-09-05'`, which DuckDB answers by casting the string, fails when the query runs today (komira-ai/komira#2630).
- `filter` writes the condition into the query text: build it from your own code, never from what a user typed.
- `apache-arrow` gives a date as a `number`, its milliseconds since the Unix epoch at midnight UTC. `new Date(v).toISOString()` writes it in UTC, so the first ten characters are the date with no time zone in between; a method that reads local time, such as `getDate()` or `toLocaleDateString()`, can give the day before west of UTC.
- A range that holds no date answers no row: the loop prints nothing after the column names.
- Rows come back in no promised order unless the query sorts them, so the query ends in `ORDER BY`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- [How do I group by month or week?](../80-group-month-week/page.md) (rank 80)
