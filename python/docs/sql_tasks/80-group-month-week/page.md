# How do I group by month or week?

Cut the date down with `date_trunc('month', d)` or `date_trunc('week', d)`, `GROUP BY` that and `ORDER BY` it; or group by `year(d)` and `month(d)`.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: orders with
-- the day each was placed, as ISO text, which read_csv reads as a date.
COPY (
  SELECT 1 AS order_id, '2026-09-08' AS order_date, 10 AS amount
  UNION ALL SELECT 2, '2026-09-21', 20
  UNION ALL SELECT 3, '2026-09-24', 5
  UNION ALL SELECT 4, '2026-10-05', 40
  UNION ALL SELECT 5, '2026-10-07', 15
  UNION ALL SELECT 6, '2026-10-31', 30
  UNION ALL SELECT 7, '2026-11-01', 25
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- date_trunc('month', d) is the first day of d's month: GROUP BY it counts
-- the orders of each month. The outer query prints the month's parts and
-- ORDER BY sorts the months by date.
SELECT year(month_start) AS year, month(month_start) AS month, n, total
FROM (
  SELECT month_start, count(*) AS n, sum(amount) AS total
  FROM (SELECT date_trunc('month', order_date) AS month_start, amount FROM read_csv('orders.csv'))
  GROUP BY month_start
)
ORDER BY month_start;

-- date_trunc('week', d) is the Monday that starts d's week. Sunday
-- 2026-11-01 is in November's group above, and in the week of Monday
-- 2026-10-26 here.
SELECT year(week_start) AS year, month(week_start) AS month, day(week_start) AS day, n, total
FROM (
  SELECT week_start, count(*) AS n, sum(amount) AS total
  FROM (SELECT date_trunc('week', order_date) AS week_start, amount FROM read_csv('orders.csv'))
  GROUP BY week_start
)
ORDER BY week_start;

-- The same months with the year and the month as two columns of their
-- own, grouped by both.
SELECT year(order_date) AS year, month(order_date) AS month, count(*) AS n
FROM read_csv('orders.csv')
GROUP BY year(order_date), month(order_date)
ORDER BY year, month;
```

Output:

<!-- include expected_output.txt -->
```text
Count
7
year	month	n	total
2026	9	3	35
2026	10	3	85
2026	11	1	25
year	month	day	n	total
2026	9	7	1	10
2026	9	21	2	25
2026	10	5	2	55
2026	10	26	2	55
year	month	n
2026	9	3
2026	10	3
2026	11	1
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

- `date_trunc('week', d)` is the Monday that starts `d`'s week (ISO weeks), and `date_trunc('month', d)` the first day of `d`'s month, so a week can fall in two months: Sunday 2026-11-01 counts in November's month and in the week of Monday 2026-10-26. The other units are `'day'`, `'quarter'` and `'year'`.
- The CSV reader types a column of `YYYY-MM-DD` values as a date, and `date_trunc` of a date gives a date (DuckDB widens the date and gives a timestamp; the day it names is the same).
- The example prints the period's parts, `year`, `month` and `day`, which are integers, rather than the date itself: the Python lines and the TypeScript lines print a date differently, and no expression turns a date or a timestamp into text yet: `CAST(d AS VARCHAR)` and `strftime` are refused by name.
- `count(*)` is an integer, and a `sum()` of an integer column is a `DECIMAL(38, 0)`, which both runs print as its digits.
- A month or week with no rows has no row in the answer: komira does not fill gaps, so a period without orders is missing rather than 0 (filling the gaps is komira-ai/komira#2343).
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I resample a time series to daily, weekly or monthly?](../38-resample-time-series-daily-weekly-monthly/page.md) (rank 38)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I compute a rolling average?](../76-compute-rolling-average/page.md) (rank 76)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
