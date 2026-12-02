# How do I compute each row's percent of its group total?

Divide by a window `SUM(...) OVER (PARTITION BY group)` in the same `SELECT`: it puts the group's total beside every row, and `round(x, 1)` keeps one decimal.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 'east' AS region, 'Ana' AS rep, 120 AS amount
  UNION ALL SELECT 'east', 'Bo', 80
  UNION ALL SELECT 'west', 'Cy', 50
  UNION ALL SELECT 'west', 'Di', 150
  UNION ALL SELECT 'west', 'Ed', 100
  UNION ALL SELECT 'north', 'Flo', 200
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- SUM(amount) OVER (PARTITION BY region) is each row's group total, beside
-- the row, and the division reads it in the same SELECT. round() gives a
-- whole percent, a DOUBLE, which the cast makes an integer.
SELECT region, rep, amount,
  SUM(amount) OVER (PARTITION BY region) AS total,
  CAST(round(amount * 100.0 / SUM(amount) OVER (PARTITION BY region)) AS BIGINT) AS pct
FROM read_csv('sales.csv')
ORDER BY region, rep;

-- One decimal: round(x, 1) rounds the percent to tenths, halves away from
-- zero. It stays a DOUBLE, so the outer query writes it as text from its
-- tenths, an integer, with a point before the last digit; concat() joins the
-- parts, none NULL here.
SELECT region, rep,
  concat(CAST(tenths // 10 AS VARCHAR), '.', CAST(tenths % 10 AS VARCHAR)) AS pct
FROM (
  SELECT region, rep,
    CAST(round(amount * 100.0 / SUM(amount) OVER (PARTITION BY region), 1) * 10 AS BIGINT) AS tenths
  FROM read_csv('sales.csv')
) AS shares
ORDER BY region, rep;

-- OVER () with no partition is the grand total: each row's percent of all.
SELECT rep, amount,
  CAST(round(amount * 100.0 / SUM(amount) OVER ()) AS BIGINT) AS pct_of_all
FROM read_csv('sales.csv')
ORDER BY rep;
```

Output:

<!-- include expected_output.txt -->
```text
Count
6
region	rep	amount	total	pct
east	Ana	120	200	60
east	Bo	80	200	40
north	Flo	200	200	100
west	Cy	50	300	17
west	Di	150	300	50
west	Ed	100	300	33
region	rep	pct
east	Ana	60.0
east	Bo	40.0
north	Flo	100.0
west	Cy	16.7
west	Di	50.0
west	Ed	33.3
rep	amount	pct_of_all
Ana	120	17
Bo	80	11
Cy	50	7
Di	150	21
Ed	100	14
Flo	200	29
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (6).
- Each row stays: the window puts the group total beside every row, unlike `GROUP BY`, which collapses the rows. A window function can sit inside any `SELECT` expression, as in `amount * 100.0 / SUM(amount) OVER (PARTITION BY region)`.
- `OVER ()`, with no partition, is the total of every row: the third query gives each row's percent of all sales.
- `round(x, 1)` rounds to one decimal, halves away from zero, as DuckDB does: `round(2.25, 1)` is 2.3. A negative digit count rounds left of the point, and `trunc(x, 1)` cuts toward zero. The pandas-shaped `Series.round` rounds halves to even instead, as pandas does.
- The rounded percent is a `DOUBLE`, so the second query writes it as text: ten times it, cast to `BIGINT`, is its tenths, and `concat` puts a point before the last digit. `concat` skips a NULL part, and no part is NULL here; the `||` operator is refused by name today, because DuckDB's `||` gives NULL for a NULL part.
- A percent is a `DOUBLE`, which Python writes as `60.0` and JavaScript as `60`, and `CAST(<float> AS VARCHAR)` is refused by name today. So the example prints whole numbers and text only, and the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
