# How do I add a new column computed from other columns?

Write the arithmetic as a `SELECT` expression with an alias: `SELECT item, qty + spare AS stock FROM read_csv('orders.csv')` returns the new column beside the others.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows. Prices are
-- whole numbers of cents.
COPY (
  SELECT 'pen' AS item, 5 AS qty, 1 AS spare, 250 AS price
  UNION ALL SELECT 'ink', 3, 0, 725
  UNION ALL SELECT 'pad', 4, 2, 600
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- Each computed column is an expression with an alias in SELECT. An
-- integer plus or times an integer is an integer, and // divides two
-- integers and drops the remainder.
SELECT item, qty + spare AS stock, price * qty AS total,
  (qty + spare) // 2 AS half
FROM read_csv('orders.csv')
ORDER BY item;

-- A computed column can feed another one through a subquery in FROM.
SELECT item, stock, stock * 2 AS doubled
FROM (SELECT item, qty + spare AS stock FROM read_csv('orders.csv')) AS t
ORDER BY item;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
item	stock	total	half
ink	3	2175	1
pad	6	2400	3
pen	6	1250	3
item	stock	doubled
ink	3	6
pad	6	12
pen	6	12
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes the file and answers one column, `Count`, with the number of rows it wrote (3). The file is read in the query, with `read_csv('orders.csv')`.
- A computed column is any expression in the `SELECT` list; `AS name` names it. The columns of the table stay available beside it.
- `+`, `-` and `*` of two integer columns give an integer. `//` divides two integers and drops the remainder, so `(qty + spare) // 2` is `1` for a stock of 3. `/` is true division and always gives a float, as in DuckDB: `3 / 2` is `1.5`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes. A float would print as `7.0` in Python and `7` in JavaScript, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's prices are whole numbers of cents and it divides with `//`.
- A column named in `SELECT` cannot be used by another expression of the same `SELECT`. To build on `stock`, select it in a subquery in `FROM` and use it in the outer query, as the second query does.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- How do I add a column with if/else (case when) logic? (rank 30)
- How do I change a column's data type? (rank 12)
- How do I apply a function to every value in a column? (rank 17)
