# How do I cross join two tables?

Write `CROSS JOIN`, or a comma between the tables with no join condition: every row of one table is paired with every row of the other.

<!-- include example.sql -->
```sql
-- The two input files, made by COPY over a query of literal rows.
COPY (
  SELECT 'S' AS size
  UNION ALL SELECT 'M'
  UNION ALL SELECT 'L'
) TO 'sizes.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 'red' AS color, 1 AS code
  UNION ALL SELECT 'blue', 2
) TO 'colors.csv' (FORMAT csv, HEADER true);

-- CROSS JOIN pairs every row of one table with every row of the other, and
-- takes no ON: 3 sizes and 2 colors give 6 rows.
SELECT s.size AS size, c.color AS color, c.code AS code
FROM read_csv('sizes.csv') AS s CROSS JOIN read_csv('colors.csv') AS c
ORDER BY size, color;

-- A comma between the tables, with no join condition, is the same join.
SELECT count(*) AS n
FROM read_csv('sizes.csv') AS s, read_csv('colors.csv') AS c;

-- When one side is empty, so is the cross join: no color has code 5.
SELECT count(*) AS n
FROM read_csv('sizes.csv') AS s
  CROSS JOIN (SELECT color FROM read_csv('colors.csv') WHERE code = 5) AS c;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
Count
2
size	color	code
L	blue	2
L	red	1
M	blue	2
M	red	1
S	blue	2
S	red	1
n
6
n
0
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

- The two input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (3 and 2). The files are read in the query, with `read_csv('<file>')`.
- The result has as many rows as the two tables multiplied: 3 sizes by 2 colors is 6 rows, and a side with no rows gives none. A cross join of two large tables is very large, so filter first, or ask whether a join on a key is what you want.
- A cross join takes no `ON` and no `USING`.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY`, with keys that leave no ties among the rows you print.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
