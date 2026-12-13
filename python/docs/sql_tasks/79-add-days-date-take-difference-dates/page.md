# How do I add days to a date or take the difference between dates?

Take the difference in days with `date_diff('day', a, b)`, and add days with `+ 7` or `+ INTERVAL '7' DAY`, to a date column or a constant date.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: orders with
-- the day each was placed and the day it shipped, as ISO text, which
-- read_csv reads back as a date.
COPY (
  SELECT 1 AS id, '2027-01-30' AS order_date, '2027-02-02' AS ship_date
  UNION ALL SELECT 2, '2028-02-27', '2028-03-01'
  UNION ALL SELECT 3, '2028-03-05', '2028-03-05'
  UNION ALL SELECT 4, '2026-12-30', '2027-01-03'
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- date_diff('day', a, b) is the number of days from a to b, an integer.
-- The days of each date print as integers too.
SELECT id, month(order_date) AS month, day(order_date) AS day,
  date_diff('day', order_date, ship_date) AS days
FROM read_csv('orders.csv')
ORDER BY id;

-- A date column plus a number of days stays a date: order_date + 7 is a
-- week on. Plus an INTERVAL it is a timestamp; a month keeps the day of the
-- month, or takes the month's last day (2027-01-30 plus a month is
-- 2027-02-28). month() and day() read both.
SELECT id, day(order_date + 7) AS week_on_day,
  month(order_date + INTERVAL '1' MONTH) AS next_month,
  day(order_date + INTERVAL '1' MONTH) AS next_month_day
FROM read_csv('orders.csv')
ORDER BY id;

-- A shifted date column compares with another date column: the orders that
-- shipped more than three days after they were placed.
SELECT id
FROM read_csv('orders.csv')
WHERE ship_date > order_date + INTERVAL '3' DAY
ORDER BY id;

-- A constant date shifts the same way. Here it ends a range: the orders that
-- shipped in the week from 2028-02-27.
SELECT id
FROM read_csv('orders.csv')
WHERE ship_date BETWEEN DATE '2028-02-27' AND DATE '2028-02-27' + INTERVAL '7' DAY
ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
id	month	day	days
1	1	30	3
2	2	27	3
3	3	5	0
4	12	30	4
id	week_on_day	next_month	next_month_day
1	6	2	28
2	5	3	27
3	12	4	5
4	6	1	30
id
4
id
2
3
```

To run the statements:

1. Save them as `example.sql` in an empty folder.
2. Python: run `pip install komira`, save the lines below as `run_sql.py` in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (the lines use top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save the lines below as `run_sql.ts`, and run `node run_sql.ts` there.

<!-- include run_sql.py -->
```python
import komira

with komira.Session() as s:
    for statement in filter(str.strip, open("example.sql").read().split(";\n")):
        table = s.sql(statement).to_arrow()
        print("\t".join(table.column_names))
        for row in table.to_pylist():
            print("\t".join("NULL" if v is None else str(v) for v in row.values()))
```

<!-- include run_sql.ts -->
```typescript
import { readFileSync } from "node:fs";
import { Session } from "@komira-ai/komira";

const s = new Session();
for (const statement of readFileSync("example.sql", "utf8").split(";\n").filter((q) => q.trim())) {
  const table = await (await s.sql(statement)).toArrow();
  const names = table.schema.fields.map((f) => f.name);
  console.log(names.join("\t"));
  for (const row of table) {
    console.log(names.map((n) => { const v: unknown = row[n]; return v == null ? "NULL" : String(v); }).join("\t"));
  }
}
s.close();
```

## Notes

- A date plus or minus a number of days (`order_date + 7`, `order_date - 7`, `7 + order_date`) is a date, as in DuckDB. A date plus or minus an `INTERVAL` (`order_date + INTERVAL '7' DAY`, the units day, week, month and year, the interval on either side, or `date_add(order_date, INTERVAL '1' MONTH)`) is a timestamp at midnight, as in DuckDB; compared with a date column it compares as that date at midnight, so the `WHERE` above keeps only the orders that shipped on a later day than three days on.
- A month or a year keeps the day of the month, or takes the month's last day when that day does not exist: 2027-01-30 plus a month is 2027-02-28, 2028-02-29 minus a year is 2027-02-28.
- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes the dates as ISO text and answers one column, `Count`, with the number of rows it wrote (4). `read_csv` reads a column whose every value is `YYYY-MM-DD` back as a date.
- `date_diff('day', a, b)` counts the day boundaries crossed from `a` to `b`, so it is negative when `b` is before `a`, and it counts across a month's or a year's end: 2028-02-27 to 2028-03-01 is 3 days in a leap year, and 2026-12-30 to 2027-01-03 is 4. It answers an integer, NULL when either date is NULL.
- `DATE '2028-02-27' + INTERVAL '7' DAY` is 2028-03-05; the last query uses the sum as the end of a `BETWEEN`, which keeps both ends. A constant date plus a constant interval is worked out when the query is prepared and stays a date, where DuckDB answers a timestamp; compared with a date column it selects the same rows.
- The interval's count must be a constant: `INTERVAL (n) DAY` with a column for the count is refused by name, as is a date plus an integer column.
- The example prints months and days, which are integers, and not a date or a timestamp itself: the Python lines and the TypeScript lines print a date differently, and no expression turns a date into text yet.
- There is no interval value in a query, so `date - date` giving an interval is not available: use `date_diff`.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77)
- How do I group by month or week? (rank 80)
