# How do I drop rows with missing values?

Keep the rows with `WHERE column IS NOT NULL`: join the tests with `AND` to drop a row missing any of the columns, or with `OR` to drop it only when all of them are missing.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
-- NULLIF(0, 0) is an integer NULL, which COPY writes as an empty field
-- and read_csv reads back as NULL.
COPY (
  SELECT 1 AS id, 9 AS score, 31 AS age
  UNION ALL SELECT 2, NULLIF(0, 0), 25
  UNION ALL SELECT 3, 7, NULLIF(0, 0)
  UNION ALL SELECT 4, NULLIF(0, 0), NULLIF(0, 0)
) TO 'people.csv' (FORMAT csv, HEADER true);

-- Keep the rows with no missing value: test every column with IS NOT NULL.
SELECT id, score, age
FROM read_csv('people.csv')
WHERE score IS NOT NULL AND age IS NOT NULL
ORDER BY id;

-- Test one column only: the rows whose score is present.
SELECT id, score, age
FROM read_csv('people.csv')
WHERE score IS NOT NULL
ORDER BY id;

-- OR keeps a row that has a value in at least one of the columns.
SELECT id
FROM read_csv('people.csv')
WHERE score IS NOT NULL OR age IS NOT NULL
ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
id	score	age
1	9	31
id	score	age
1	9	31
3	7	NULL
id
1
2
3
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (4).
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- The file is read in the query, with `read_csv('people.csv')`.
- `IS NOT NULL` keeps a row whose value is present. `AND` of the tests drops a row that is missing any of the columns; `OR` drops a row only when every one of the columns is missing, so the third query keeps ids 1, 2 and 3 and drops 4.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes. A float would print as `7.0` in Python and `7` in JavaScript, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's numbers are whole. A NULL prints as `NULL`.
- Rows come back in no promised order unless the query sorts them, so every query here ends in `ORDER BY id`.

## Related

- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- [How do I replace specific values such as 'N/A' with null?](../55-replace-values-with-null/page.md) (rank 55)
- How do I remove duplicate rows? (rank 13)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
