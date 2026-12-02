# How do I select columns and filter rows?

Name the columns in `SELECT` and the condition in `WHERE`: `SELECT order_id, customer, amount FROM read_csv('orders.csv') WHERE amount > 100`.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 'east' AS region, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 'west', 80
  UNION ALL SELECT 3, 'Ana', 'east', 45
  UNION ALL SELECT 4, 'Cy', 'north', 200
  UNION ALL SELECT 5, 'Bo', 'west', 150
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- The columns you want in SELECT, the condition in WHERE.
SELECT order_id, customer, amount
FROM read_csv('orders.csv')
WHERE amount > 100
ORDER BY order_id;

-- Several conditions, and a list of allowed values.
SELECT order_id, region
FROM read_csv('orders.csv')
WHERE amount >= 45 AND region IN ('east', 'north')
ORDER BY order_id;

-- Conditions on two columns, one column selected.
SELECT order_id
FROM read_csv('orders.csv')
WHERE region = 'west' AND amount > 100
ORDER BY order_id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
5
order_id	customer	amount
1	Ana	120
4	Cy	200
5	Bo	150
order_id	region
1	east
3	east
4	north
order_id
5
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes the file and answers one column, `Count`, with the number of rows it wrote (5).
- The file is read in the query, with `read_csv('orders.csv')`.
- Every column the example selects is an integer or a string, so no `CAST` to text is needed and the Python lines and the TypeScript lines print the same bytes.
- Combine conditions with `AND` and `OR`; `IN (...)` keeps rows whose value is in a list.
- A column not named in `SELECT` (here `region` and `amount` in the last query) can still be used in `WHERE`.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY order_id`.

## Related

- How do I filter rows where a value is in a list? (rank 29)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83)
