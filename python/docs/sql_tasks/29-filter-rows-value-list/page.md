# How do I filter rows where a value is in a list?

Use `WHERE region IN ('east', 'north')`; `NOT IN` keeps the other rows.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 'east' AS region, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 'west', 80
  UNION ALL SELECT 3, 'Ana', 'east', 45
  UNION ALL SELECT 4, 'Cy', 'north', 200
  UNION ALL SELECT 5, 'Bo', 'west', 150
  UNION ALL SELECT 6, 'Cy', 'south', 60
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- IN keeps the rows whose value is in the list.
SELECT order_id, region
FROM read_csv('orders.csv')
WHERE region IN ('east', 'north')
ORDER BY order_id;

-- NOT IN keeps the others.
SELECT order_id, region
FROM read_csv('orders.csv')
WHERE region NOT IN ('east', 'north')
ORDER BY order_id;

-- Numbers work the same way.
SELECT order_id, customer
FROM read_csv('orders.csv')
WHERE order_id IN (2, 4, 6)
ORDER BY order_id;

-- The list can be the answer of a query: the orders of every customer who
-- has an order in the east.
SELECT order_id, customer
FROM read_csv('orders.csv')
WHERE customer IN (SELECT customer FROM read_csv('orders.csv') WHERE region = 'east')
ORDER BY order_id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
6
order_id	region
1	east
3	east
4	north
order_id	region
2	west
5	west
6	south
order_id	customer
2	Bo
4	Cy
6	Cy
order_id	customer
1	Ana
3	Ana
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes the file and answers one column, `Count`, with the number of rows it wrote (6).
- The file is read in the query, with `read_csv('orders.csv')`.
- `IN (...)` keeps the rows whose value equals one of the list; `NOT IN (...)` keeps the others. The list holds values of the column's type: strings for `region`, integers for `order_id`.
- The list can be a query that returns one column, `IN (SELECT customer FROM ...)`: the last query keeps every order of a customer who has an order in the east.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY order_id`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)
