# How do I extract year, month and weekday from a date column?

`year(d)`, `month(d)` and `isodow(d)` (Monday is 1, Sunday 7) read the parts of a date column, and `dayname(d)` and `monthname(d)` give the weekday and the month as a name.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: the dates are
-- text in ISO form, which read_csv reads as a date.
COPY (
  SELECT 1 AS id, '2026-10-01' AS d
  UNION ALL SELECT 2, '2026-10-03'
  UNION ALL SELECT 3, '2026-11-15'
  UNION ALL SELECT 4, '2026-12-25'
) TO 'days.csv' (FORMAT csv, HEADER true);

-- year(), month() and day() read the parts of a date. isodow() counts
-- Monday as 1 and Sunday as 7; dayofweek() counts Sunday as 0.
SELECT id, year(d) AS year, month(d) AS month, day(d) AS day,
  isodow(d) AS isodow, dayofweek(d) AS dayofweek
FROM read_csv('days.csv')
ORDER BY id;

-- dayname() and monthname() give the weekday and the month as an English
-- name.
SELECT id, dayname(d) AS dayname, monthname(d) AS monthname
FROM read_csv('days.csv')
ORDER BY id;

-- The parts are ordinary values: here, each row labelled, and the rows
-- that fall on a weekend.
SELECT id, CASE WHEN isodow(d) >= 6 THEN 'weekend' ELSE 'weekday' END AS kind
FROM read_csv('days.csv')
ORDER BY id;

SELECT id
FROM read_csv('days.csv')
WHERE isodow(d) >= 6
ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
id	year	month	day	isodow	dayofweek
1	2026	10	1	4	4
2	2026	10	3	6	6
3	2026	11	15	7	0
4	2026	12	25	5	5
id	dayname	monthname
1	Thursday	October
2	Saturday	October
3	Sunday	November
4	Friday	December
id	kind
1	weekday
2	weekend
3	weekend
4	weekday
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

- `dayname` and `monthname` give English names whatever the locale, as DuckDB's do: `Monday` to `Sunday` and `January` to `December`. A timestamp gives the name of its date, and a NULL date gives NULL.
- A CSV column whose every value is `YYYY-MM-DD` is read as a date, so no conversion is needed first.
- The weekday number depends on the spelling: `isodow` counts Monday as 1 and Sunday as 7, while `dayofweek` (also `weekday`) counts Sunday as 0 and Saturday as 6. Row 3 is a Sunday and shows both.
- `quarter`, `dayofyear` and `week` read a date too, and for a timestamp column `hour`, `minute` and `second`. Every part is an integer.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I resample a time series to daily, weekly or monthly?](../38-resample-time-series-daily-weekly-monthly/page.md) (rank 38)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
- How do I filter rows by a date range? (rank 83)
