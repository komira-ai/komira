# How do I rename columns?

Give a column a new name with `AS` in `SELECT`.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 80
  UNION ALL SELECT 3, 'Cy', 45
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- AS gives a column a new name in the result.
SELECT order_id AS id, customer AS name, amount AS total
FROM read_csv('orders.csv')
ORDER BY id;

-- An alias also names a computed column, and the other columns keep their names.
SELECT order_id, customer, amount * 2 AS double_amount
FROM read_csv('orders.csv')
ORDER BY order_id;

-- A column list after a subquery's alias renames its columns by position.
SELECT x, y
FROM (SELECT order_id, amount FROM read_csv('orders.csv')) d (x, y)
ORDER BY x;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
id	name	total
1	Ana	120
2	Bo	80
3	Cy	45
order_id	customer	double_amount
1	Ana	240
2	Bo	160
3	Cy	90
x	y
1	120
2	80
3	45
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (3).
- The file is read in the query, with `read_csv('orders.csv')`.
- `expr AS name` names a column of the result, whether it is a column of the file or a computed value, and `ORDER BY` can use the new name.
- `(SELECT ...) d (x, y)` gives the columns of a subquery new names by position.
- `SELECT * RENAME (...)` is refused by name, with the advice to select the columns and rename with `AS`; the column list of a table alias (`FROM t AS x(a, b)`) and `ALTER TABLE ... RENAME COLUMN` are not supported today.
- An alias is a plain name: a double-quoted identifier such as `AS "Total Amount"` is refused (komira-ai/komira#2382).
- Every column the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- How do I lowercase, trim and replace text in a column? (rank 42)
