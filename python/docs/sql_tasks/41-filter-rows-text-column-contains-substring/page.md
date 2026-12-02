# How do I filter rows where a text column contains a substring?

Filter with `LIKE '%text%'` (`ILIKE` to ignore case), or with `contains(column, 'text')`, which takes the text literally.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS id, 'Red Widget' AS name
  UNION ALL SELECT 2, 'blue widget'
  UNION ALL SELECT 3, 'Gadget (large)'
  UNION ALL SELECT 4, 'Widget Pro'
  UNION ALL SELECT 5, 'Gizmo'
) TO 'products.csv' (FORMAT csv, HEADER true);

-- LIKE matches a pattern, where % is any text; it is case-sensitive.
SELECT id, name FROM read_csv('products.csv') WHERE name LIKE '%Widget%' ORDER BY id;

-- contains() matches the text itself, so ( needs no escaping.
SELECT id, name FROM read_csv('products.csv') WHERE contains(name, '(large)') ORDER BY id;

-- Case-insensitive: ILIKE.
SELECT id, name FROM read_csv('products.csv') WHERE name ILIKE '%widget%' ORDER BY id;

-- starts_with() matches the start of the text.
SELECT id, name FROM read_csv('products.csv') WHERE starts_with(name, 'Widget') ORDER BY id;

-- NOT LIKE keeps the rows that do not match.
SELECT id, name FROM read_csv('products.csv') WHERE name NOT LIKE '%Widget%' ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
5
id	name
1	Red Widget
4	Widget Pro
id	name
3	Gadget (large)
id	name
1	Red Widget
2	blue widget
4	Widget Pro
id	name
4	Widget Pro
id	name
2	blue widget
3	Gadget (large)
5	Gizmo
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

- In `LIKE`, `%` matches any run of text and `_` one character; `contains(name, 'text')` and `starts_with(name, 'text')` take the text literally, so `(` and `.` need no escaping.
- `LIKE` is case-sensitive, so `'%Widget%'` misses `blue widget`; `ILIKE` matches it.
- `LIKE` reads `%` and `_` in its pattern as wildcards, so to find a text that holds them, use `contains()`, which takes it literally.
- A `NULL` name matches neither `LIKE` nor `NOT LIKE`, so such a row is in neither answer.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29)
- [How do I extract part of a string with a regex?](../40-extract-part-string-regex/page.md) (rank 40)
- How do I lowercase, trim and replace text in a column? (rank 42)
