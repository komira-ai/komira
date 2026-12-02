# How do I get the top N rows per group?

Number the rows of each group with `ROW_NUMBER() OVER (PARTITION BY ... ORDER BY ...)`, then keep the rows numbered up to N, in an outer query or with `QUALIFY`.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: sales per rep,
-- in three regions.
COPY (
  SELECT 'east' AS region, 'Ana' AS rep, 120 AS amount
  UNION ALL SELECT 'east', 'Bo', 80
  UNION ALL SELECT 'east', 'Cy', 200
  UNION ALL SELECT 'east', 'Di', 150
  UNION ALL SELECT 'west', 'Ed', 90
  UNION ALL SELECT 'west', 'Flo', 60
  UNION ALL SELECT 'west', 'Gus', 300
  UNION ALL SELECT 'north', 'Hal', 50
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- Number the rows in each group with ROW_NUMBER, then keep numbers up to 2.
SELECT region, rep, amount FROM (
  SELECT region, rep, amount,
    ROW_NUMBER() OVER (PARTITION BY region ORDER BY amount DESC) AS rn
  FROM read_csv('sales.csv')) ranked
WHERE rn <= 2
ORDER BY region, amount DESC;

-- The same rows with QUALIFY, which filters on the window's result without
-- the subquery.
SELECT region, rep, amount
FROM read_csv('sales.csv')
QUALIFY ROW_NUMBER() OVER (PARTITION BY region ORDER BY amount DESC) <= 2
ORDER BY region, amount DESC;
```

Output:

<!-- include expected_output.txt -->
```text
Count
8
region	rep	amount
east	Cy	200
east	Di	150
north	Hal	50
west	Gus	300
west	Ed	90
region	rep	amount
east	Cy	200
east	Di	150
north	Hal	50
west	Gus	300
west	Ed	90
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes the file and answers one column, `Count`, with the number of rows it wrote (8).
- `rn <= 2` keeps the first two rows of each group; a group with fewer rows (north) keeps what it has. Rows tied on every `ORDER BY` key are numbered in no promised order, in DuckDB too: add a key that tells them apart (`ORDER BY amount DESC, rep`) when the cut can fall inside a tie. `RANK()` in place of `ROW_NUMBER()` keeps every row tied within the first two places.
- The subquery needs an alias (`ranked` above). `QUALIFY` filters on a window function's result the way `HAVING` filters on an aggregate's, so the second query needs no subquery.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- How do I compute a running total per group? (rank 48)
- How do I rank rows within a group? (rank 49)
