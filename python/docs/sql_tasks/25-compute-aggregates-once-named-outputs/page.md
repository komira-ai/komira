# How do I compute several aggregates at once with named outputs?

List the aggregates in one `SELECT` and name each with `AS`; add `GROUP BY` for one row per group.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 'east' AS region, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 'west', 80
  UNION ALL SELECT 3, 'Ana', 'east', 45
  UNION ALL SELECT 4, 'Cy', 'north', 200
  UNION ALL SELECT 5, 'Bo', 'west', 150
  UNION ALL SELECT 6, 'Cy', 'north', 60
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- Every aggregate is a select item, and AS names its output column.
SELECT count(*) AS orders, sum(amount) AS revenue,
  min(amount) AS smallest, max(amount) AS largest,
  count(DISTINCT customer) AS customers
FROM read_csv('orders.csv');

-- The same per group: the key columns, then the named aggregates.
SELECT region, count(*) AS orders, sum(amount) AS revenue, max(amount) AS largest
FROM read_csv('orders.csv')
GROUP BY region
ORDER BY region;
```

Output:

<!-- include expected_output.txt -->
```text
Count
6
orders	revenue	smallest	largest	customers
6	655	45	200	3
region	orders	revenue	largest
east	2	165	120
north	2	260	200
west	2	230	150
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

- `count(*)`, `sum`, `min`, `max`, `avg` and `count(DISTINCT ...)` can sit side by side in one `SELECT`, each named by its `AS`; with `GROUP BY`, the key columns come first and there is one row per group.
- `sum` of an integer column is a `DECIMAL(38, 0)` (DuckDB's is a 128-bit integer, which Arrow has no type for), and both runs print its digits. A cast around an aggregate, `CAST(sum(x) AS BIGINT)`, is refused by name today.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- How do I count rows per group? (rank 35)
