# How do I read a Parquet file?

Name the file in the query with `read_parquet('file')`, or write its name in `FROM 'file.parquet'`.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
-- NULLIF(0, 0) is an integer NULL, which Parquet stores as a null.
COPY (
  SELECT 3 AS id, 'Cy' AS name, NULLIF(0, 0) AS score
  UNION ALL SELECT 1, 'Ana', 9
  UNION ALL SELECT 2, 'Bo', 7
) TO 'people.parquet' (FORMAT parquet);

-- read_parquet names the file in the query. A null in the file reads as NULL.
SELECT * FROM read_parquet('people.parquet') ORDER BY id;

-- Choose the columns in the SELECT list.
SELECT name FROM read_parquet('people.parquet') ORDER BY name;

-- A file name in FROM reads it too.
SELECT count(*) AS n FROM 'people.parquet';
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
id	name	score
1	Ana	9
2	Bo	7
3	Cy	NULL
name
Ana
Bo
Cy
n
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.parquet' (FORMAT parquet)` writes one file and answers one column, `Count`, with the number of rows it wrote (3).
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which Parquet stores as a null and `read_parquet` reads back as NULL. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- `read_parquet('people.parquet')` and `FROM 'people.parquet'` read the file in the query, with no step to register it first. The file's footer gives the column names and types.
- `read_parquet` also takes a pattern such as `'data/*.parquet'` for many files (rank 19).
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes. The example's scores are whole numbers because a float would print as `9.0` in Python and `9` in JavaScript.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- How do I read a JSON file and write the records to a database? (rank 22)
- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
