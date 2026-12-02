# How do I compare each row with the previous row (lag, lead, change)?

`lag(sales) OVER (ORDER BY t)` reads the previous row's value and `lead(sales) OVER (ORDER BY t)` the next one's, so `sales - lag(sales) OVER (ORDER BY t)` is the change from the previous row.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: daily sales,
-- one row per step t.
COPY (
  SELECT 1 AS t, 10 AS sales
  UNION ALL SELECT 2, 13
  UNION ALL SELECT 3, 13
  UNION ALL SELECT 4, 9
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- lag looks at the previous row in the window's order, lead at the next
-- one; both read NULL where there is no such row. The change from the
-- previous row is the value minus its lag.
SELECT t, sales,
  lag(sales) OVER (ORDER BY t) AS prev,
  lead(sales) OVER (ORDER BY t) AS nxt,
  sales - lag(sales) OVER (ORDER BY t) AS change
FROM read_csv('sales.csv')
ORDER BY t;

-- The change as a whole percent of the previous value (round() gives a
-- DOUBLE, which the cast makes an integer), and the direction as a word.
SELECT t, sales,
  CAST(round((sales - prev) * 100.0 / prev) AS BIGINT) AS pct,
  CASE WHEN prev IS NULL THEN 'first'
    WHEN sales > prev THEN 'up'
    WHEN sales < prev THEN 'down'
    ELSE 'same' END AS direction
FROM (
  SELECT t, sales, lag(sales) OVER (ORDER BY t) AS prev
  FROM read_csv('sales.csv')
) AS steps
ORDER BY t;
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
t	sales	prev	nxt	change
1	10	NULL	13	NULL
2	13	10	13	3
3	13	13	9	0
4	9	13	NULL	-4
t	sales	pct	direction
1	10	NULL	first
2	13	30	up
3	13	0	same
4	9	-31	down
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (4).
- `lag(x)` is the value of `x` one row back in the window's order, and `lead(x)` one row ahead. The first row has no previous row and the last no next one, so they read NULL there, and so does the change.
- A window function can sit inside an expression: `sales - lag(sales) OVER (ORDER BY t)` is the change in one `SELECT` item. Add `PARTITION BY k` to the `OVER` clause to compare within each group, so the first row of every group has no previous row.
- The second query takes the lag once, in a subquery, and the outer query names it `prev`. `(sales - prev) * 100.0 / prev` is a `DOUBLE`, the change as a percent of the previous value; `round` and the cast to `BIGINT` make it a whole percent (-30.8 is -31), which both runs print the same, and NULL stays NULL.
- The `CASE` writes the direction as a word. A `CASE` over text needs its `ELSE` today (one with no `ELSE` is refused by name), so `same` is the `ELSE`, and the first row, whose `prev` is NULL, has its own `WHEN`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so both queries end in `ORDER BY`.

## Related

- [How do I compute a rolling average?](../76-compute-rolling-average/page.md) (rank 76)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
