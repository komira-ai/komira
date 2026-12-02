# How do I standardize inconsistent category spellings?

Trim and lower-case the column, then map the remaining misspellings with a lookup table joined in or a `CASE`.

<!-- include example.sql -->
```sql
-- The input files, made by COPY over queries of literal rows: sales whose
-- category is spelled several ways, and a table of known misspellings and
-- what each should become.
COPY (
  SELECT 1 AS id, 'Books' AS category, 10 AS amount
  UNION ALL SELECT 2, '  books', 20
  UNION ALL SELECT 3, 'BOOKS ', 5
  UNION ALL SELECT 4, 'Toys', 7
  UNION ALL SELECT 5, 'toys', 8
  UNION ALL SELECT 6, 'Tys', 3
  UNION ALL SELECT 7, 'Games', 4
  UNION ALL SELECT 8, 'games', 6
) TO 'sales.csv' (FORMAT csv, HEADER true);
COPY (
  SELECT 'tys' AS raw, 'toys' AS clean
) TO 'fixes.csv' (FORMAT csv, HEADER true);

-- The spellings as they are, each between brackets to show its spaces:
-- eight values for three categories.
SELECT concat('[', category, ']') AS category, count(*) AS n
FROM read_csv('sales.csv')
GROUP BY category
ORDER BY category;

-- trim and lower, then map the known misspellings through the lookup
-- table: LEFT JOIN keeps every sale, and coalesce keeps the cleaned value
-- where the table has no fix for it.
SELECT coalesce(f.clean, c.category) AS category, sum(c.amount) AS total
FROM (
  SELECT lower(trim(category)) AS category, amount
  FROM read_csv('sales.csv')
) AS c
LEFT JOIN read_csv('fixes.csv') AS f ON c.category = f.raw
GROUP BY 1
ORDER BY 1;

-- For a few fixes, a CASE does it without a table.
SELECT category, count(*) AS n
FROM (
  SELECT CASE WHEN lower(trim(category)) = 'tys' THEN 'toys'
    ELSE lower(trim(category)) END AS category
  FROM read_csv('sales.csv')
) AS cleaned
GROUP BY category
ORDER BY category;
```

Output:

<!-- include expected_output.txt -->
```text
Count
8
Count
1
category	n
[  books]	1
[BOOKS ]	1
[Books]	1
[Games]	1
[Toys]	1
[Tys]	1
[games]	1
[toys]	1
category	total
books	35
games	10
toys	18
category	n
books	3
games	2
toys	3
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (8). A second `COPY` writes `fixes.csv`, one row.
- The first query shows the spellings as they are, each between brackets so that its spaces show: eight values for three categories.
- `trim()` removes the spaces at both ends and `lower()` fixes the case, so `Books`, `  books` and `BOOKS ` become `books` and group together.
- A lookup table (`fixes.csv`, joined with `LEFT JOIN` and `coalesce`) turns known misspellings into the right value and leaves every other value as cleaned; a `CASE` does the same for a few fixes.
- The `sum()` of an integer column is a `DECIMAL(38, 0)` (DuckDB's is a 128-bit integer, which Arrow has no type for), and both the Python lines and the TypeScript lines print it as its digits.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)
- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- How do I replace specific values such as 'N/A' with null? (rank 55)
