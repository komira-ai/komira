# How do I split a string column into several columns?

Take each part with its own `regexp_extract`, one capture group of the same pattern per column.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows. Cy has one
-- name only.
COPY (
  SELECT 1 AS id, 'Ana Smith' AS full_name
  UNION ALL SELECT 2, 'Bo Lee'
  UNION ALL SELECT 3, 'Cy'
) TO 'people.csv' (FORMAT csv, HEADER true);

-- One regexp_extract per part, each taking one capture group of the same
-- pattern, beside the name they come from. A part the string lacks is '',
-- printed as nothing.
SELECT id,
  regexp_extract(full_name, '^(\S+) ?(.*)$', 1) AS first,
  regexp_extract(full_name, '^(\S+) ?(.*)$', 2) AS last,
  full_name
FROM read_csv('people.csv')
ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
id	first	last	full_name
1	Ana	Smith	Ana Smith
2	Bo	Lee	Bo Lee
3	Cy		Cy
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

- This form is partial: it splits with a pattern, not on a separator. `split_part(s, ' ', 2)`, which DuckDB defines over a list subscript (`string_split(s, ' ')[2]`), is refused by name today (`probe_split_part.sql` holds the refusal), and so is the subscript itself: the engine has no expression that indexes a list yet (komira-ai/komira#2375). `string_split` alone works, and gives the pieces as one list per row.
- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes the file and answers one column, `Count`, with the number of rows it wrote (3).
- `regexp_extract(s, pattern, group)` gives the text that capture group `group` matched, and `''` when the pattern does not match or the group matched nothing. In `^(\S+) ?(.*)$` group 1 is the first run of non-space characters and group 2 is everything after the space that follows it, so a name of three words puts the last two in `last`.
- Cy has one name only, so its `last` is the empty string, printed as nothing between two tabs.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- How do I filter rows where a text column contains a substring? (rank 41)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)
- [How do I concatenate string columns?](../43-concatenate-string-columns/page.md) (rank 43)
