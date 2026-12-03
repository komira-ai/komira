# How do I apply a function to every value in a column?

Write the function as a built-in SQL function in `SELECT`, `WHERE` or an aggregate, and the engine runs it over every value of the column. A function of your own is not available yet, so this form is partial.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows. Prices are
-- whole numbers of cents.
COPY (
  SELECT 'ana' AS name, 1050 AS price, 4 AS qty
  UNION ALL SELECT 'bo', 325, 9
  UNION ALL SELECT 'cy', 800, 16
) TO 'items.csv' (FORMAT csv, HEADER true);

-- A function of a column is an expression in SELECT, and the engine runs it
-- over every value of the column.
SELECT name, upper(name) AS shout, length(name) AS letters,
  replace(name, 'a', '4') AS swapped, price * 2 AS double_price,
  abs(qty - 10) AS gap,
  CASE WHEN price > 500 THEN 'high' ELSE 'low' END AS band
FROM read_csv('items.csv')
ORDER BY name;

-- A function of a column can also filter rows, or feed an aggregate.
SELECT name
FROM read_csv('items.csv')
WHERE length(name) > 2
ORDER BY name;

SELECT sum(abs(qty - 10)) AS total_gap, max(length(name)) AS longest
FROM read_csv('items.csv');
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
name	shout	letters	swapped	double_price	gap	band
ana	ANA	3	4n4	2100	6	high
bo	BO	2	bo	650	1	low
cy	CY	2	cy	1600	6	high
name
ana
total_gap	longest
13	3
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'items.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (3).
- A function of a column is an expression: `upper(name)`, `length(name)`, `replace(name, 'a', '4')`, `abs(qty - 10)`, `price * 2` and `CASE WHEN ... END` each give one value per row. The same expression can sit in `WHERE`, as in `WHERE length(name) > 2`, or inside an aggregate, as in `sum(abs(qty - 10))`.
- Pick the built-in function that does what your function does. The ones the engine has are the scalar functions of DuckDB that its function table lists, such as `lower`, `trim`, `substr`, `concat`, `sqrt`, `power` and `round(x)`.
- What is missing is a function of your own. A name that is not a built-in is refused by name, and `probe_user_function.sql` beside this page calls `shout(name)` and must fail with the line in `probe_user_function.error.txt`: the engine says no function is declared under that name. SQL has no statement that declares a function of your own today; calling one from SQL is komira-ai/komira#2330.
- `round(x, digits)` is refused by name: only `round(x)` runs.
- The day the probe runs to the end, this page's check goes red, and the page and the catalogue status change with it.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes. A float would print as `7.0` in Python and `7` in JavaScript, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's numbers are whole: prices are in cents, and `sqrt` is left out because it gives a float.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
