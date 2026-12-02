# How do I extract part of a string with a regex?

`regexp_extract(text, pattern, group)` returns the text of one capture group of a regular expression.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS id, 'ana@shop.example' AS contact
  UNION ALL SELECT 2, 'bo@mail.example'
  UNION ALL SELECT 3, 'no email'
  UNION ALL SELECT 4, 'cy@shop.example'
) TO 'contacts.csv' (FORMAT csv, HEADER true);

-- regexp_extract(text, pattern, group) returns the text of one capture
-- group, and an empty string where the pattern does not match (row 3).
SELECT id,
  regexp_extract(contact, '^([a-z]+)@', 1) AS name,
  regexp_extract(contact, '@([a-z.]+)', 1) AS domain,
  contact
FROM read_csv('contacts.csv')
ORDER BY id;

-- Group 0 is the whole match. regexp_matches keeps the rows that match.
SELECT id, regexp_extract(contact, '[a-z]+@shop', 0) AS matched
FROM read_csv('contacts.csv')
WHERE regexp_matches(contact, '@shop[.]')
ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
id	name	domain	contact
1	ana	shop.example	ana@shop.example
2	bo	mail.example	bo@mail.example
3			no email
4	cy	shop.example	cy@shop.example
id	matched
1	ana@shop
4	cy@shop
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

- A string the pattern does not match gives an empty string `''`, as in DuckDB, where pandas gives `NaN`: row 3 shows it in `name` and `domain`. `nullif(..., '')`, which would turn it into `NULL`, is refused today for a text column, so the example prints `contact` after the parts, where an empty value is easy to see.
- `group` is an integer literal: 1 is the first pair of parentheses, and 0 (or leaving it out) is the whole match. The pattern is a string literal too. To ignore case, pass DuckDB's option letter `'i'` as a fourth argument.
- `regexp_matches(text, pattern)` is true when the pattern matches anywhere in the text, so it keeps the matching rows in `WHERE`. `[.]` matches a dot itself.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
- How do I lowercase, trim and replace text in a column? (rank 42)
- How do I split a string column into several columns? (rank 44)
