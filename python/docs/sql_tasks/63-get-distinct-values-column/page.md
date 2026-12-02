# How do I get the distinct values of a column?

Use `SELECT DISTINCT column`, and `count(DISTINCT column)` for how many there are.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 'east' AS region
  UNION ALL SELECT 2, 'Bo', 'west'
  UNION ALL SELECT 3, 'Ana', 'east'
  UNION ALL SELECT 4, 'Cy', 'north'
  UNION ALL SELECT 5, 'Bo', 'west'
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- DISTINCT keeps one row per value, sorted for a stable order.
SELECT DISTINCT region
FROM read_csv('orders.csv')
ORDER BY region;

-- count(DISTINCT ...) is how many values there are.
SELECT count(DISTINCT region) AS regions
FROM read_csv('orders.csv');

-- Over two columns, DISTINCT keeps one row per pair that occurs.
SELECT DISTINCT customer, region
FROM read_csv('orders.csv')
ORDER BY customer;
```

Output:

<!-- include expected_output.txt -->
```text
Count
5
region
east
north
west
regions
3
customer	region
Ana	east
Bo	west
Cy	north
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
- `DISTINCT` gives the values in no promised order: add `ORDER BY` before you rely on the order, as the example does.
- Over several columns, `SELECT DISTINCT customer, region` keeps one row per combination that occurs, not the distinct values of each column on its own.

## Related

- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- How do I find (not drop) duplicate rows? (rank 57)
