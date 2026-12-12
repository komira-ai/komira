# How do I concatenate string columns?

Join the columns and the text between them with `||`, or call `concat`, or `concat_ws` with a separator, in the `SELECT` list. `||` gives NULL when any value is NULL; `concat` and `concat_ws` skip a NULL value.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows. Bo has no
-- middle initial: QUOTE '' writes the empty string as an empty field, which
-- read_csv reads back as NULL.
COPY (
  SELECT 1 AS id, 'Ana' AS first, 'Q' AS middle, 'Diaz' AS last
  UNION ALL SELECT 2, 'Bo', '', 'Lee'
  UNION ALL SELECT 3, 'Cy', 'R', 'Ito'
) TO 'people.csv' (FORMAT csv, HEADER true, QUOTE '');

-- concat joins the values as they are.
SELECT id, concat(first, ' ', last) AS name
FROM read_csv('people.csv')
ORDER BY id;

-- concat_ws puts a separator between the values and skips a missing one.
SELECT id, concat_ws(' ', first, middle, last) AS name
FROM read_csv('people.csv')
ORDER BY id;

-- || joins two values and gives NULL when either is NULL: Bo has no middle
-- initial, so the whole name is NULL.
SELECT id, first || ' ' || middle || ' ' || last AS name
FROM read_csv('people.csv')
ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
id	name
1	Ana Diaz
2	Bo Lee
3	Cy Ito
id	name
1	Ana Q Diaz
2	Bo Lee
3	Cy R Ito
id	name
1	Ana Q Diaz
2	NULL
3	Cy R Ito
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

- `a || b` is NULL when either side is NULL, as in DuckDB, so Bo's name in the last query is NULL. A side that is not a string is refused by name: DuckDB casts it to text, and here you write `CAST(x AS VARCHAR)`.
- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true, QUOTE '')` writes the file and answers one column, `Count`, with the number of rows it wrote (3).
- `QUOTE ''` makes `COPY` write no quotes, so Bo's empty middle initial is an empty field, which `read_csv` reads back as NULL. With the default quote `COPY` writes it as `""`, which reads back as an empty string, and `concat_ws` keeps an empty string: Bo's name would have two spaces. A literal NULL string is refused today in a query of literal rows.
- `concat` joins its arguments as they are and skips a NULL one. `concat_ws(sep, ...)` puts `sep` between the values and skips a NULL one together with its separator, so Bo's name has one space, not two.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- How do I filter rows where a text column contains a substring? (rank 41)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44)
