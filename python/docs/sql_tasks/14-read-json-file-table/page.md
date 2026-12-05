# How do I read a JSON file into a table?

Read a JSON Lines file (one object per line) as a table with `read_json('file.jsonl')` in the `FROM` clause, then query it like any other table.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: FORMAT json
-- writes JSON Lines, one object per line. NULLIF(0, 0) is an integer NULL,
-- which COPY writes as null.
COPY (
  SELECT 1 AS id, 'ana' AS name, 9 AS score
  UNION ALL SELECT 2, 'bo', 7
  UNION ALL SELECT 3, 'cy', NULLIF(0, 0)
) TO 'people.jsonl' (FORMAT json);

-- read_json reads the file as a table: the column names and types come from the file.
SELECT id, name, score
FROM read_json('people.jsonl')
ORDER BY id;

-- A table from a file is queried like any other.
SELECT count(*) AS n, count(score) AS scored, max(score) AS best
FROM read_json('people.jsonl');

-- A bare file name in FROM reads the same file.
SELECT name
FROM 'people.jsonl'
WHERE score IS NULL;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
id	name	score
1	ana	9
2	bo	7
3	cy	NULL
n	scored	best
3	2	9
name
cy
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.jsonl' (FORMAT json)` writes JSON Lines, one object per line, and answers one column, `Count`, with the number of rows it wrote (3).
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as `null` in the file. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value, and SQL cannot write a record that lacks a key.
- komira reads newline-delimited JSON (JSON Lines), one object per line. The engine infers column names and types from the start of the file; the rows are read when a query runs. A `null`, or a key a record lacks, reads as NULL: `count(score)` counts the 2 values that are not NULL among the 3 rows.
- `read_json('file')`, `read_json_auto('file')` and `read_ndjson('file')` are all table functions of the `FROM` clause, and a bare `FROM 'file.jsonl'` reads the same file. `read_json` reads one file: a pattern naming several files is not read.
- A file that is one JSON array of records (`[{...}, {...}]`) is read too: `read_json('file', format='auto')` (the default) reads a file whose first non-blank character is `[` as an array and any other as JSON Lines; `format='array'` on a JSON Lines file and `format='newline_delimited'` on an array file are refused.
- A record's nested object is a STRUCT column whose fields are the keys seen in any record, in the order first seen. Select a field with `s.field`, or every field with `unnest(s)`.
- Not read, and refused by name: a list (an array value) inside a record, an object nested inside a nested object (only one level is read), an object in one record and a plain value in another, a column whose only objects are empty, and an array whose elements are not objects (an array of arrays). Lists and deeper nesting are tracked by komira-ai/komira#2515.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- How do I flatten nested JSON into columns? (rank 45)
- How do I read a JSON file and write the records to a database? (rank 22)
