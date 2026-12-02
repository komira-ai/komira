# How do I filter rows by a date range?

Compare the date column with `DATE '...'` literals in `WHERE`: `BETWEEN` keeps both ends, and `>=` with `<` leaves the end out.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: the dates are
-- ISO text (YYYY-MM-DD), which read_csv reads as a date.
COPY (
  SELECT 1 AS id, 'pen' AS item, '2026-09-01' AS order_date
  UNION ALL SELECT 2, 'ink', '2026-09-03'
  UNION ALL SELECT 3, 'pad', '2026-09-05'
  UNION ALL SELECT 4, 'pen', '2026-09-07'
  UNION ALL SELECT 5, 'cap', '2026-09-10'
  UNION ALL SELECT 6, 'ink', '2026-09-12'
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- BETWEEN keeps both ends. The query prints the day of each date.
SELECT id, item, day(order_date) AS day
FROM read_csv('orders.csv')
WHERE order_date BETWEEN DATE '2026-09-03' AND DATE '2026-09-07'
ORDER BY id;

-- Half-open: from a date up to, not including, seven days later.
SELECT id
FROM read_csv('orders.csv')
WHERE order_date >= DATE '2026-09-05'
  AND order_date < DATE '2026-09-05' + INTERVAL '7' DAY
ORDER BY id;

-- A range that holds no date answers no row.
SELECT id
FROM read_csv('orders.csv')
WHERE order_date BETWEEN DATE '2026-10-01' AND DATE '2026-10-31'
ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
6
id	item	day
2	ink	3
3	pad	5
4	pen	7
id
3
4
5
id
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

- A CSV column whose every value is `YYYY-MM-DD` is read as a date, so no conversion is needed first.
- `BETWEEN a AND b` means `>= a AND <= b`, so both ends are kept. The half-open form `>= start AND < next_start` has no end to get wrong when a range runs to the end of a day or a month.
- `DATE '2026-09-05' + INTERVAL '7' DAY` is worked out when the query is bound, so the date it starts from is a literal; a date column plus an interval is refused by name today (komira-ai/komira#2388, [rank 79](../79-add-days-date-take-difference-dates/page.md)).
- Compare with a `DATE '...'` literal, not a string: `order_date >= '2026-09-05'`, which DuckDB answers by casting the string, fails when the query runs today (komira-ai/komira#2630).
- A range that holds no date answers no row: the third query prints its column name and nothing else.
- The example prints the day of each date, an integer, rather than the date itself: the Python lines and the TypeScript lines print a date differently, and no expression turns a date or a timestamp into text yet: `CAST(d AS VARCHAR)` and `strftime` are refused by name.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- [How do I group by month or week?](../80-group-month-week/page.md) (rank 80)
