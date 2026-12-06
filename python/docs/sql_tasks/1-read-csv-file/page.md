# How do I read a CSV file?

Read it in the query with `read_csv('<file>')`: `SELECT * FROM read_csv('people.csv')` takes the column names from the header line and the types from the rows.

<!-- include example.sql -->
```sql
-- A small CSV file to read, made by COPY over a query of literal rows.
-- NULLIF(0, 0) is an integer NULL, which COPY writes as an empty field.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 'Oslo' AS city, 9 AS score
  UNION ALL SELECT 2, 'Bo', 'Lima', 7
  UNION ALL SELECT 3, 'Cy', 'Oslo', NULLIF(0, 0)
) TO 'people.csv' (FORMAT csv, HEADER true);

-- read_csv reads the file in the query: the column names come from the
-- header line and the types from the rows, and an empty field reads as
-- NULL.
SELECT * FROM read_csv('people.csv') ORDER BY id;

-- The header line and the delimiter can be named: header = false reads
-- every line as a row, with the columns named column0, column1, ...
SELECT column0, column1
FROM read_csv('people.csv', header = false, delim = ',')
ORDER BY column0;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
id	name	city	score
1	Ana	Oslo	9
2	Bo	Lima	7
3	Cy	Oslo	NULL
column0	column1
1	Ana
2	Bo
3	Cy
id	name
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote.
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- An empty field reads as NULL, printed `NULL`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes. A float would print as `7.0` in Python and `7` in JavaScript, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's numbers are whole.
- `read_csv` takes options after the file name, each written `name = value`: `header` (`true` by default) and `delim` (one character; `sep` and `delimiter` are the same option). With `header = false` the header line is read as a row, so here every column is text, and the columns are named `column0`, `column1`, ... as DuckDB names them.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- How do I read a Parquet file? (rank 15)
- How do I read many files matching a pattern into one table? (rank 19)
- [How do I read a CSV with an odd delimiter, no header or extra lines?](../100-read-csv-odd-delimiter-no-header/page.md) (rank 100)
- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
