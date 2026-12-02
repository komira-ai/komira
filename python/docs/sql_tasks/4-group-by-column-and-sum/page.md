# How do I group by a column and sum another column?

Use `GROUP BY` on the column and `sum()` on the other: `SELECT region, sum(amount) FROM read_csv('orders.csv') GROUP BY region ORDER BY region`.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'east' AS region, 120 AS amount
  UNION ALL SELECT 2, 'west', 80
  UNION ALL SELECT 3, 'east', 45
  UNION ALL SELECT 4, 'north', 200
  UNION ALL SELECT 5, 'west', 150
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- GROUP BY the column, sum() the other, ORDER BY to fix the row order.
SELECT region, sum(amount) AS total
FROM read_csv('orders.csv')
GROUP BY region
ORDER BY region;

-- Several aggregates in one pass, each named.
SELECT region, count(*) AS orders, sum(amount) AS total, max(amount) AS largest
FROM read_csv('orders.csv')
GROUP BY region
ORDER BY region;
```

Output:

<!-- include expected_output.txt -->
```text
Count
5
region	total
east	165
north	200
west	230
region	orders	total	largest
east	2	165	120
north	1	200	200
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5).
- The CSV file is read in the query, with `read_csv('orders.csv')`.
- `GROUP BY` promises no row order, so the queries end in `ORDER BY region`, which leaves no ties because each region is one row.
- A `sum()` of an integer column is a `DECIMAL(38, 0)` (DuckDB's is a 128-bit integer, which Arrow has no type for), and both the Python lines and the TypeScript lines print it as its digits. `count(*)` and `max()` of an integer column are integers.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes. A float would print as `7.0` in Python and `7` in JavaScript, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's numbers are whole.
- A `NULL` in the key column forms a group of its own, and `sum()` skips `NULL` values.

## Related

- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
