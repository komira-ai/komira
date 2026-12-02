# How do I find (not drop) duplicate rows?

Group by the columns that define a duplicate and keep the groups with `count(*) > 1`, or put a window count on every row and filter on it; `row_number()` keeps only the extra copies.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 'ana@example.com' AS email
  UNION ALL SELECT 2, 'Bo', 'bo@example.com'
  UNION ALL SELECT 3, 'Ana B', 'ana@example.com'
  UNION ALL SELECT 4, 'Cy', 'cy@example.com'
  UNION ALL SELECT 5, 'Bo', 'bo@example.com'
  UNION ALL SELECT 6, 'Bo', 'bo@example.com'
) TO 'people.csv' (FORMAT csv, HEADER true);

-- Group by the columns that define a duplicate and keep the groups seen
-- twice or more.
SELECT email, count(*) AS n
FROM read_csv('people.csv')
GROUP BY email
HAVING count(*) > 1
ORDER BY email;

-- The key is every column named: name and email together find only Bo.
SELECT name, email, count(*) AS n
FROM read_csv('people.csv')
GROUP BY name, email
HAVING count(*) > 1
ORDER BY name, email;

-- A window count keeps every row of each duplicated group, whole.
SELECT id, name, email
FROM (
  SELECT id, name, email, count(*) OVER (PARTITION BY email) AS n
  FROM read_csv('people.csv')
) AS counted
WHERE n > 1
ORDER BY id;

-- Only the extra copies: number the rows of each group and keep the later
-- ones, so the first row of a group is not reported.
SELECT id, name, email
FROM (
  SELECT id, name, email,
    row_number() OVER (PARTITION BY name, email ORDER BY id) AS rn
  FROM read_csv('people.csv')
) AS numbered
WHERE rn > 1
ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
6
email	n
ana@example.com	2
bo@example.com	3
name	email	n
Bo	bo@example.com	3
id	name	email
1	Ana	ana@example.com
2	Bo	bo@example.com
3	Ana B	ana@example.com
5	Bo	bo@example.com
6	Bo	bo@example.com
id	name	email
5	Bo	bo@example.com
6	Bo	bo@example.com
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (6).
- The first query lists each duplicated key with how many rows share it. The third keeps every row of a duplicated group; the fourth numbers the rows of a group with `row_number()` and keeps only the later copies, so the first row of each group is not reported.
- Name the columns of the key in `GROUP BY` / `PARTITION BY`: `email` alone finds rows 1 and 3 as duplicates, while `name, email` together does not, as the second query shows.
- A window function cannot be filtered in the `WHERE` of its own `SELECT`, so the window count and the row number are computed in a subquery and filtered outside it.
- `GROUP BY` puts every row whose key is NULL in one group, so rows with no email are reported as duplicates of each other; add `WHERE email IS NOT NULL` to leave them out.
- A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
- [How do I standardize inconsistent category spellings?](../58-standardize-inconsistent-category-spellings/page.md) (rank 58)
