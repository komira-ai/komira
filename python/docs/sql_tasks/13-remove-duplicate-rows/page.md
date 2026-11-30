# How do I remove duplicate rows?

Use `SELECT DISTINCT` to drop the rows that are equal on every column. To keep one whole row per value of some columns, number the rows with `row_number() OVER (PARTITION BY ...)` in a derived table and keep number 1.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows. Rows 1 and 2
-- are each written twice.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 'Oslo' AS city
  UNION ALL SELECT 2, 'Bo', 'Rome'
  UNION ALL SELECT 1, 'Ana', 'Oslo'
  UNION ALL SELECT 3, 'Cy', 'Oslo'
  UNION ALL SELECT 2, 'Bo', 'Rome'
  UNION ALL SELECT 4, 'Ana', 'Lima'
) TO 'people.csv' (FORMAT csv, HEADER true);

-- DISTINCT drops the rows that are equal on every column.
SELECT DISTINCT id, name, city
FROM read_csv('people.csv')
ORDER BY id;

-- One row per name: number the rows of each name in a derived table,
-- and keep number 1 in the outer query. ORDER BY in the window chooses
-- which row of a name is kept.
SELECT id, name, city
FROM (
  SELECT id, name, city,
    row_number() OVER (PARTITION BY name ORDER BY id) AS n
  FROM read_csv('people.csv')
) d
WHERE n = 1
ORDER BY id;

-- Keep only the rows that no other row equals: group on every column
-- and keep the groups of one row.
SELECT id, name, city
FROM read_csv('people.csv')
GROUP BY id, name, city
HAVING count(*) = 1
ORDER BY id;

-- How many rows are left once the copies are dropped.
SELECT count(*) AS rows_kept
FROM (SELECT DISTINCT id, name, city FROM read_csv('people.csv')) d;

-- Only the names: select the column first.
SELECT DISTINCT name
FROM read_csv('people.csv')
ORDER BY name;
```

Output:

<!-- include expected_output.txt -->
```text
Count
6
id	name	city
1	Ana	Oslo
2	Bo	Rome
3	Cy	Oslo
4	Ana	Lima
id	name	city
1	Ana	Oslo
2	Bo	Rome
3	Cy	Oslo
id	name	city
3	Cy	Oslo
4	Ana	Lima
rows_kept
4
name
Ana
Bo
Cy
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (6). Rows 1 and 2 are written twice.
- `SELECT DISTINCT id, name, city` compares every column, so the two copies of row 1 and of row 2 become one each and four rows are left. Rows 1 and 4 share a name but differ in city, so both stay.
- To keep one whole row per value of some columns, number the rows of each value with `row_number() OVER (PARTITION BY name ORDER BY id)` in a derived table and filter on `n = 1` in the outer query. The `ORDER BY` inside the window chooses which row of a name survives: here the lowest id, so Ana keeps row 1.
- `GROUP BY` on every column with `HAVING count(*) = 1` keeps only the rows that no other row equals: rows 3 and 4, since rows 1 and 2 each have a copy.
- `SELECT DISTINCT name` gives the distinct values of one column.
- `SELECT DISTINCT ON (...)` is refused by name today, and so is the `QUALIFY` clause: write the window in a derived table and filter it from the outer query, as the example does.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- How do I validate data: nulls, uniqueness, ranges? (rank 59)
