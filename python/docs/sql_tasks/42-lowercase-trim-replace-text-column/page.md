# How do I lowercase, trim and replace text in a column?

Call `lower`, `trim` and `replace` on the column in the `SELECT` list; they nest, so one expression does all three.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: names with
-- spaces at their ends, mixed case and a hyphen.
COPY (
  SELECT 1 AS id, '  Ana SMITH ' AS name
  UNION ALL SELECT 2, 'bo-JONES'
  UNION ALL SELECT 3, ' cy   LEE'
) TO 'people.csv' (FORMAT csv, HEADER true);

-- lower, trim and replace compose as functions: trim takes the spaces off
-- both ends, lower the case, and replace turns each '-' into a space.
SELECT id, replace(lower(trim(name)), '-', ' ') AS name
FROM read_csv('people.csv')
ORDER BY id;

-- trim leaves the spaces inside a value: the lengths before and after.
SELECT id, length(name) AS before, length(trim(name)) AS after
FROM read_csv('people.csv')
ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
id	name
1	ana smith
2	bo jones
3	cy   lee
id	before	after
1	12	9
2	8	8
3	9	8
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes the file and answers one column, `Count`, with the number of rows it wrote (3).
- `trim(s)` takes the spaces off both ends of a value and leaves the ones inside, as the second query shows: `' cy   LEE'` keeps its three inner spaces. `ltrim` and `rtrim` take them off one end only. With a second argument, `trim(s, chars)`, `ltrim(s, chars)` and `rtrim(s, chars)` take off any of the characters of `chars` instead of spaces, as DuckDB does.
- `replace(s, from, to)` replaces every occurrence of `from`, and matches it as plain text, not as a pattern. `lower` and `upper` change the case of every letter.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- How do I filter rows where a text column contains a substring? (rank 41)
- [How do I concatenate string columns?](../43-concatenate-string-columns/page.md) (rank 43)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44)
