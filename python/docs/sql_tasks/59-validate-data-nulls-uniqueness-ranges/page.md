# How do I validate data: nulls, uniqueness, ranges?

Write each rule as a query that counts the rows breaking it, put the counts in one result, a row per rule, with `UNION ALL`, then list the rows that break them.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: a missing age,
-- an id used twice, ages outside 0..120, and one at 120. NULLIF(0, 0) is an
-- integer NULL, which COPY writes as an empty field and read_csv reads back
-- as NULL.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 34 AS age
  UNION ALL SELECT 2, 'Bo', NULLIF(0, 0)
  UNION ALL SELECT 3, 'Cy', 29
  UNION ALL SELECT 3, 'Di', 150
  UNION ALL SELECT 5, 'Eva', 41
  UNION ALL SELECT 6, 'Ed', -2
  UNION ALL SELECT 7, 'Flo', 120
) TO 'people.csv' (FORMAT csv, HEADER true);

-- One count per rule, of the rows that break it; 0 means the rule holds.
-- A comparison such as age < 0 is never true for a NULL age, so the nulls
-- are counted by a rule of their own.
SELECT rule, CASE WHEN bad = 0 THEN 'ok' ELSE 'FAIL' END AS result, bad
FROM (
  SELECT 'name is null' AS rule, count(*) AS bad
  FROM read_csv('people.csv') WHERE name IS NULL
  UNION ALL SELECT 'age is null', count(*)
  FROM read_csv('people.csv') WHERE age IS NULL
  UNION ALL SELECT 'age outside 0..120', count(*)
  FROM read_csv('people.csv') WHERE age < 0 OR age > 120
  UNION ALL SELECT 'id repeated', count(*)
  FROM (SELECT id FROM read_csv('people.csv') GROUP BY id HAVING count(*) > 1) AS d
) AS checks
ORDER BY rule;

-- The rows that break the null and range rules, not just their count.
SELECT id, name, age
FROM read_csv('people.csv')
WHERE name IS NULL OR age IS NULL OR age < 0 OR age > 120
ORDER BY id, name;

-- The rows whose id is used more than once, from a window count.
SELECT id, name, age
FROM (
  SELECT id, name, age, count(*) OVER (PARTITION BY id) AS n
  FROM read_csv('people.csv')
) AS counted
WHERE n > 1
ORDER BY id, name;
```

Output:

<!-- include expected_output.txt -->
```text
Count
7
rule	result	bad
age is null	FAIL	1
age outside 0..120	FAIL	2
id repeated	FAIL	1
name is null	ok	0
id	name	age
2	Bo	NULL
3	Di	150
6	Ed	-2
id	name	age
3	Cy	29
3	Di	150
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (7).
- Each check is a plain `count(*)` with a `WHERE` (nulls, ranges) or a `GROUP BY ... HAVING count(*) > 1` (uniqueness); a count of 0 means the rule holds, and the `CASE` writes `ok` or `FAIL` beside it. `UNION ALL` promises no order, so the outer query sorts by the rule's name.
- A comparison such as `age < 0` is never true for a NULL age, so row 2 is counted by `age is null` alone. The range is inclusive: row 7, aged 120, breaks no rule.
- The id 3 appears twice, so `id repeated` counts one id; the last query lists both of its rows, from a window count over the id.
- The name of every row is given, so `name is null` holds and prints `ok`. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value, where the Python example's has a missing name.
- To stop a pipeline on a failure, test the counts in the program that runs the statements, or fail when any line says `FAIL`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- How do I convert a column to numbers, turning bad values into null? (rank 60)
- [How do I detect outliers?](../56-detect-outliers/page.md) (rank 56)
