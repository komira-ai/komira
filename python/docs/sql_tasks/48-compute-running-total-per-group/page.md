# How do I compute a running total per group?

Use `SUM(...) OVER (PARTITION BY group ORDER BY ... ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)`: each row gets the sum of its group's rows up to and including it.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: sales per store
-- and day, not in order. South sells twice on day 2, and north's day 4 has no
-- amount: NULLIF(0, 0) is an integer NULL, which COPY writes as an empty field.
COPY (
  SELECT 'north' AS store, 2 AS day, 30 AS amount
  UNION ALL SELECT 'south', 1, 5
  UNION ALL SELECT 'north', 1, 10
  UNION ALL SELECT 'south', 2, 15
  UNION ALL SELECT 'north', 3, 20
  UNION ALL SELECT 'south', 2, 25
  UNION ALL SELECT 'north', 4, NULLIF(0, 0)
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- One running total per store: the window adds each row to the rows before
-- it in its partition. amount breaks the tie between south's two day-2 rows,
-- so the order, and each running total, is fixed.
SELECT store, day, amount,
  SUM(amount) OVER (PARTITION BY store ORDER BY day, amount
    ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running
FROM read_csv('sales.csv')
ORDER BY store, day, amount;

-- Without ROWS, the default frame takes rows with equal ORDER BY values as
-- one step: both of south's day-2 rows get the total through day 2.
SELECT store, day, amount,
  SUM(amount) OVER (PARTITION BY store ORDER BY day) AS through_day
FROM read_csv('sales.csv')
ORDER BY store, day, amount;
```

Output:

<!-- include expected_output.txt -->
```text
Count
7
store	day	amount	running
north	1	10	10
north	2	30	40
north	3	20	60
north	4	NULL	60
south	1	5	5
south	2	15	20
south	2	25	45
store	day	amount	through_day
north	1	10	10
north	2	30	40
north	3	20	60
north	4	NULL	60
south	1	5	5
south	2	15	45
south	2	25	45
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (7). North's day 4 amount is `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL.
- `PARTITION BY store` starts a new total for each store, and `ORDER BY` inside `OVER` sets the order the rows are added in. It does not sort the result: the query's own `ORDER BY` does.
- The frame `ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW` adds each row to the rows before it. Without `ROWS`, the default frame takes rows with equal `ORDER BY` values as one step, so both of south's day-2 rows get 45, the total through day 2.
- With `ROWS`, rows that tie in the window's `ORDER BY` are added in no promised order. Add a column that breaks the tie, as `ORDER BY day, amount` does, to fix each row's total.
- `SUM` skips a NULL, so north's day 4 keeps the total through day 3, 60. The pandas-shaped `cumsum()` of the Python page leaves a missing value missing instead.
- A `SUM` window over an integer column is an integer, so the Python lines and the TypeScript lines print the same bytes.

## Related

- How do I get the top N rows per group? (rank 47)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
