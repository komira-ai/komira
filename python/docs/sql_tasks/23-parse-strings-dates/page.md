# How do I parse strings into dates?

`read_csv` reads ISO text (`2026-09-15`) as a date; for any other format, rebuild the text in ISO form with `substr` and `concat`, write it to a file, and read that file. `CAST` and `strptime` do not parse text yet.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: the dates
-- are text in ISO form, YYYY-MM-DD.
COPY (
  SELECT 1 AS id, '2026-09-15' AS shipped
  UNION ALL SELECT 2, '2026-10-01'
  UNION ALL SELECT 3, '2026-12-31'
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- read_csv reads ISO text as a date, so the date functions and a
-- comparison with DATE '...' work on the column as it is read.
SELECT id, year(shipped) AS year, month(shipped) AS month, day(shipped) AS day,
  date_diff('day', DATE '2026-09-01', shipped) AS days
FROM read_csv('orders.csv')
WHERE shipped >= DATE '2026-10-01'
ORDER BY id;

-- Any other format, here MM/DD/YYYY, is read as text.
COPY (
  SELECT 1 AS id, '09/15/2026' AS shipped
  UNION ALL SELECT 2, '10/20/2026'
  UNION ALL SELECT 3, '12/31/2026'
) TO 'us_orders.csv' (FORMAT csv, HEADER true);

-- Rebuild the text in ISO form with substr and concat, and write it to a
-- new file: read_csv reads that file's column as a date.
COPY (
  SELECT id,
    concat(substr(shipped, 7, 4), '-', substr(shipped, 1, 2), '-', substr(shipped, 4, 2)) AS shipped
  FROM read_csv('us_orders.csv')
  ORDER BY id
) TO 'us_orders_iso.csv' (FORMAT csv, HEADER true);

SELECT id, year(shipped) AS year, month(shipped) AS month, day(shipped) AS day
FROM read_csv('us_orders_iso.csv')
WHERE shipped < DATE '2026-12-01'
ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
id	year	month	day	days
2	2026	10	1	30
3	2026	12	31	121
Count
3
Count
3
id	year	month	day
1	2026	9	15
2	2026	10	20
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

- This form is partial: SQL cannot yet turn text into a date inside a query. `CAST(<text> AS DATE)` and `strptime` are refused by name (komira-ai/komira#2366); `probe_cast_date.sql` and `probe_strptime.sql` beside this page try both and must fail with the lines of their `.error.txt` files. The day one runs, this page's check goes red, and the page and the catalogue status change with it.
- `read_csv` types a column of `YYYY-MM-DD` values as a date, so `year`, `month`, `day`, `date_diff` and comparisons with `DATE '...'` work on it with no parsing step.
- The other format is rebuilt as text: `substr(text, start, length)` takes each part of `MM/DD/YYYY` by its position, and `concat` joins the parts in ISO order. Written to a CSV file with `COPY`, the column reads back as a date. The rebuild takes characters by position, so it trusts every value to be in that format.
- The example prints the parts of each date, `year`, `month` and `day`, which are integers: the Python lines and the TypeScript lines print a date differently, and an integer the same.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I extract year, month and weekday from a date column?](../39-extract-year-month-weekday-date-column/page.md) (rank 39)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)
