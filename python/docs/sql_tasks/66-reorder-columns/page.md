# How do I reorder columns?

The columns come out in the order the `SELECT` list names them: name every column, in the order you want.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 80
  UNION ALL SELECT 3, 'Cy', 200
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- LIMIT 0 answers no row: the file's column names, in the file's order.
SELECT * FROM read_csv('orders.csv') LIMIT 0;

-- The columns come out in the order SELECT names them.
SELECT amount, order_id, customer FROM read_csv('orders.csv') ORDER BY order_id;

-- To move one column to the front, name it first, then the others.
SELECT customer, order_id, amount FROM read_csv('orders.csv') ORDER BY order_id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
order_id	customer	amount
amount	order_id	customer
120	1	Ana
80	2	Bo
200	3	Cy
customer	order_id	amount
Ana	1	120
Bo	2	80
Cy	3	200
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (3). The file is read in the query, with `read_csv('orders.csv')`.
- `LIMIT 0` answers the columns of a query and no row, so it shows the file's column names in the file's order.
- A query gives a new answer; the file does not change. A column the `SELECT` list leaves out is not in the answer, so name every column to keep them all.
- To move one column, name it where it goes and the others in their order. A star beside other items, as in DuckDB's `SELECT customer, * EXCLUDE (customer)`, is refused today with `SQL not supported: '*' mixed with other SELECT items` (komira-ai/komira#2622).
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns rows ends in `ORDER BY order_id`.

## Related

- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
