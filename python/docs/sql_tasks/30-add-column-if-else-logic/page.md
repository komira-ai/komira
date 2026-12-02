# How do I add a column with if/else (case when) logic?

Use `CASE WHEN ... THEN ... ELSE ... END` in the `SELECT` list, and name the new column with `AS`.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows. NULLIF(0, 0)
-- is an integer NULL, which COPY writes as an empty field: order 5 has no
-- amount.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 80
  UNION ALL SELECT 3, 'Cy', 45
  UNION ALL SELECT 4, 'Ana', 200
  UNION ALL SELECT 5, 'Bo', NULLIF(0, 0)
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- CASE WHEN tries the branches in order; ELSE covers the rest.
SELECT order_id, amount,
  CASE WHEN amount >= 100 THEN 'large'
       WHEN amount >= 50 THEN 'medium'
       WHEN amount IS NULL THEN 'unknown'
       ELSE 'small' END AS size
FROM read_csv('orders.csv')
ORDER BY order_id;

-- Without the IS NULL branch, a NULL amount matches no WHEN, so ELSE
-- takes it.
SELECT order_id, amount,
  CASE WHEN amount >= 100 THEN 'large'
       WHEN amount >= 50 THEN 'medium'
       ELSE 'small' END AS size
FROM read_csv('orders.csv')
ORDER BY order_id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
5
order_id	amount	size
1	120	large
2	80	medium
3	45	small
4	200	large
5	NULL	unknown
order_id	amount	size
1	120	large
2	80	medium
3	45	small
4	200	large
5	NULL	small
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes the file and answers one column, `Count`, with the number of rows it wrote (5). `NULLIF(0, 0)` is an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL; a bare `NULL` in a query of literal rows is refused today.
- `CASE` tries its `WHEN` branches in order and takes the first that holds; a row no branch holds for gets the `ELSE` value, or NULL if there is no `ELSE`.
- A comparison with NULL is not true, so a missing amount falls through to the next branch. The first query catches it with `WHEN amount IS NULL`; the second has no such branch, so order 5 gets `small` from `ELSE`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY order_id`.

## Related

- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29)
