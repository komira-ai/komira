# How do I compute a rolling average?

Average over a window of rows: `avg(sales) OVER (ORDER BY day_no ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)` is the mean of each row and the two rows before it.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: sales per day.
COPY (
  SELECT 1 AS day_no, 10 AS sales
  UNION ALL SELECT 2, 20
  UNION ALL SELECT 3, 60
  UNION ALL SELECT 4, 40
  UNION ALL SELECT 5, 50
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- avg over the row and the two before it, in day order: the first rows
-- average over the rows there are. The average is a DOUBLE, so the inner
-- query keeps it in whole tenths, and the outer one writes the tenths as
-- text with a point before the last digit.
SELECT day_no, sales,
  concat(CAST(tenths // 10 AS VARCHAR), '.', CAST(tenths % 10 AS VARCHAR)) AS avg3
FROM (
  SELECT day_no, sales,
    CAST(round(avg(sales) OVER (ORDER BY day_no
      ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) * 10) AS BIGINT) AS tenths
  FROM read_csv('sales.csv')
) AS rolled
ORDER BY day_no;

-- count over the same window says how many rows each average read: keep
-- the rows whose window is full to average over exactly three days.
SELECT day_no, n,
  concat(CAST(tenths // 10 AS VARCHAR), '.', CAST(tenths % 10 AS VARCHAR)) AS avg3
FROM (
  SELECT day_no,
    count(sales) OVER (ORDER BY day_no ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) AS n,
    CAST(round(avg(sales) OVER (ORDER BY day_no
      ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) * 10) AS BIGINT) AS tenths
  FROM read_csv('sales.csv')
) AS rolled
WHERE n = 3
ORDER BY day_no;
```

Output:

<!-- include expected_output.txt -->
```text
Count
5
day_no	sales	avg3
1	10	10.0
2	20	15.0
3	60	30.0
4	40	40.0
5	50	50.0
day_no	n	avg3
3	3	30.0
4	3	40.0
5	3	50.0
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5).
- The window is the row and the two rows before it in the `ORDER BY`, so the first two rows average over fewer than three values: day 2's 15.0 is the mean of 10 and 20. `ROWS` counts rows, not days, so a day missing from the data does not widen the window.
- `count(sales)` over the same window is the number of values each average read. The second query keeps the rows where it is 3, the averages over three whole days. pandas' `rolling(3)` gives NULL on the first two rows instead; the example cannot print that NULL as text, because a `CASE` over text with no `ELSE` (a NULL `ELSE`) is refused by name today.
- `avg` of an integer column is a `DOUBLE`, which the Python lines print as `15.0` and the TypeScript lines as `15`, and `CAST(<float> AS VARCHAR)` is refused by name today. So the inner query rounds the average to whole tenths, `CAST(round(avg(...) OVER (...) * 10) AS BIGINT)`, and the outer query writes the tenths as text with `concat`: the whole part, a point and the last digit. Both runs then print the same bytes.
- `PARTITION BY` in the `OVER` clause starts the window again for each group, as the running total of rank 48 does.
- Rows come back in no promised order unless the query sorts them, so both queries end in `ORDER BY`.

## Related

- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77)
- [How do I group by month or week?](../80-group-month-week/page.md) (rank 80)
