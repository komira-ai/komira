# How do I find and fill missing values?

Find missing values with `IS NULL` and `count(*) - count(column)`, and fill them with `COALESCE(column, value)`.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
-- NULLIF(0, 0) is an integer NULL, which COPY writes as an empty field
-- and read_csv reads back as NULL.
COPY (
  SELECT 1 AS id, 'Oslo' AS city, 12 AS score, 3 AS qty
  UNION ALL SELECT 2, 'Bergen', 8, NULLIF(0, 0)
  UNION ALL SELECT 3, 'Lima', NULLIF(0, 0), NULLIF(0, 0)
  UNION ALL SELECT 4, 'Rome', NULLIF(0, 0), NULLIF(0, 0)
) TO 'readings.csv' (FORMAT csv, HEADER true);

-- IS NULL finds the rows with a missing value.
SELECT id
FROM read_csv('readings.csv')
WHERE score IS NULL
ORDER BY id;

-- count(*) counts the rows and count(column) the values that are not NULL,
-- so their difference is the number of missing values of each column.
SELECT count(*) - count(city) AS city_missing,
  count(*) - count(score) AS score_missing,
  count(*) - count(qty) AS qty_missing
FROM read_csv('readings.csv');

-- COALESCE puts a value where one is missing.
SELECT id, COALESCE(score, 0) AS score, COALESCE(qty, 0) AS qty
FROM read_csv('readings.csv')
ORDER BY id;

-- A column that says whether a value is present.
SELECT id, CASE WHEN score IS NULL THEN 'no' ELSE 'yes' END AS has_score
FROM read_csv('readings.csv')
ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
id
3
4
city_missing	score_missing	qty_missing
0	2	3
id	score	qty
1	12	3
2	8	0
3	0	0
4	0	0
id	has_score
1	yes
2	yes
3	no
4	no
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'readings.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (4).
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- A missing value is NULL. `count(*)` counts the rows and `count(column)` the values that are not NULL, so their difference is the number of missing values: 0 for city, 2 for score and 3 for qty.
- `WHERE score IS NULL` keeps the rows whose score is missing; `IS NOT NULL` keeps the others. A comparison such as `score = NULL` is never true, so it finds nothing.
- `COALESCE(a, b)` gives `a` unless it is NULL, then `b`, so `COALESCE(score, 0)` puts 0 where the score is missing. `IFNULL(a, b)` is the same for two arguments.
- `CASE WHEN score IS NULL THEN 'no' ELSE 'yes' END` makes a column that says whether a value is present, as text.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes. A float would print as `7.0` in Python and `7` in JavaScript, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's numbers are whole.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I replace specific values such as 'N/A' with null?](../55-replace-values-with-null/page.md) (rank 55)
- How do I change a column's data type? (rank 12)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
