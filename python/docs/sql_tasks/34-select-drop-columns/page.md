# How do I select or drop columns?

Name the columns you want in the `SELECT` list, in the order you want them. To drop columns and keep the rest, write `SELECT * EXCLUDE (...)`.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 'east' AS region, 120 AS amount, 'gift' AS note
  UNION ALL SELECT 2, 'Bo', 'west', 80, 'rush'
  UNION ALL SELECT 3, 'Cy', 'north', 200, 'gift'
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- LIMIT 0 answers no row, so it prints the file's column names alone.
SELECT * FROM read_csv('orders.csv') LIMIT 0;

-- Name the columns you want, in the order you want them.
SELECT order_id, customer, amount FROM read_csv('orders.csv') ORDER BY order_id;

-- * EXCLUDE drops the columns it names and keeps the rest in the file's order.
SELECT * EXCLUDE (region, note) FROM read_csv('orders.csv') ORDER BY order_id;

-- One name may go without the parentheses.
SELECT * EXCLUDE note FROM read_csv('orders.csv') ORDER BY order_id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
order_id	customer	region	amount	note
order_id	customer	amount
1	Ana	120
2	Bo	80
3	Cy	200
order_id	customer	amount
1	Ana	120
2	Bo	80
3	Cy	200
order_id	customer	region	amount
1	Ana	east	120
2	Bo	west	80
3	Cy	north	200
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (3). The file is read in the query, with `read_csv('orders.csv')`.
- `LIMIT 0` answers the columns of a query and no row, so it is a quick way to see a file's column names.
- `SELECT * EXCLUDE (region, note)` is every column but those named, in the table's order, as in DuckDB; one name may go without the parentheses (`* EXCLUDE note`), and the names match in any case. A table-qualified star takes the list too: `SELECT o.* EXCLUDE (note) FROM orders AS o JOIN customers AS c ON ...`. Over a join, `* EXCLUDE (k)` drops the column `k` of both sides.
- A name the star does not have, and a list that names every column, are refused at bind, naming them. DuckDB's `* REPLACE (...)` and `* RENAME (...)` are not built and are refused by name: write the column with its expression or `AS` instead.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns rows ends in `ORDER BY order_id`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I reorder columns?](../66-reorder-columns/page.md) (rank 66)
