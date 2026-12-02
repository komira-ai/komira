# How do I resample a time series to daily, weekly or monthly?

`date_trunc('day' | 'week' | 'month', <date>)` cuts each date down to the start of its bucket; `GROUP BY` that bucket and aggregate.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: one row per
-- sale, its date as ISO text and its amount in cents.
COPY (
  SELECT '2026-10-01' AS sold_on, 1050 AS cents
  UNION ALL SELECT '2026-10-01', 450
  UNION ALL SELECT '2026-10-02', 2000
  UNION ALL SELECT '2026-10-05', 750
  UNION ALL SELECT '2026-10-07', 850
  UNION ALL SELECT '2026-10-31', 400
  UNION ALL SELECT '2026-11-02', 650
  UNION ALL SELECT '2026-11-03', 950
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- date_trunc cuts each date down to the start of its day; GROUP BY the
-- bucket sums each one. The outer query prints the bucket's parts.
SELECT year(bucket) AS year, month(bucket) AS month, day(bucket) AS day, total, n
FROM (
  SELECT bucket, sum(cents) AS total, count(*) AS n
  FROM (SELECT date_trunc('day', sold_on) AS bucket, cents FROM read_csv('sales.csv'))
  GROUP BY bucket
)
ORDER BY bucket;

-- A week starts on Monday: 2026-10-01 and 2026-10-02 fall in the week of
-- 2026-09-28.
SELECT year(bucket) AS year, month(bucket) AS month, day(bucket) AS day, total, n
FROM (
  SELECT bucket, sum(cents) AS total, count(*) AS n
  FROM (SELECT date_trunc('week', sold_on) AS bucket, cents FROM read_csv('sales.csv'))
  GROUP BY bucket
)
ORDER BY bucket;

-- A month is named by its first day.
SELECT year(bucket) AS year, month(bucket) AS month, day(bucket) AS day, total, n
FROM (
  SELECT bucket, sum(cents) AS total, count(*) AS n
  FROM (SELECT date_trunc('month', sold_on) AS bucket, cents FROM read_csv('sales.csv'))
  GROUP BY bucket
)
ORDER BY bucket;
```

Output:

<!-- include expected_output.txt -->
```text
Count
8
year	month	day	total	n
2026	10	1	1500	2
2026	10	2	2000	1
2026	10	5	750	1
2026	10	7	850	1
2026	10	31	400	1
2026	11	2	650	1
2026	11	3	950	1
year	month	day	total	n
2026	9	28	3500	3
2026	10	5	1600	2
2026	10	26	400	1
2026	11	2	1600	2
year	month	day	total	n
2026	10	1	5500	6
2026	11	1	1600	2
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

- `date_trunc('week', ...)` starts the week on Monday: 2026-10-01 and 2026-10-02 fall in the week of 2026-09-28. The other units are `'day'`, `'month'`, `'quarter'` and `'year'`.
- The CSV reader types a column of `YYYY-MM-DD` values as a date, and `date_trunc` of a date gives a date (DuckDB widens the date and gives a timestamp; the day it names is the same).
- The example prints the bucket's parts, `year`, `month` and `day`, which are integers, rather than the date itself: the Python lines and the TypeScript lines print a date differently, and an integer the same.
- The amounts are whole cents, so `sum` and every value printed is an integer: a float would print as `15.0` in Python and `15` in JavaScript. A `sum()` of an integer column is a `DECIMAL(38, 0)`, which both print as its digits.
- A bucket with no rows has no row in the answer: komira does not fill gaps, so a day, week or month without sales is missing rather than 0 (filling the gaps is komira-ai/komira#2343). A row with no date is in no bucket.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I group by month or week?](../80-group-month-week/page.md) (rank 80)
- How do I fill gaps in a time series so every date is present? (rank 81)
- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
