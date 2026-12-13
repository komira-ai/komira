# How do I read a JSON file and write the records to a database?

Read a JSON Lines file as a table with `read_json('file.jsonl')` in the `FROM` clause and query it; komira's SQL does not write the rows into a database table yet, which the Python page of this question does with `to_sql`.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: FORMAT json
-- writes JSON Lines, one object per line. NULLIF(0, 0) is an integer NULL,
-- which COPY writes as null.
COPY (
  SELECT 1 AS id, 'ana' AS name, 'click' AS kind, 120 AS ms
  UNION ALL SELECT 2, 'bo', 'view', 40
  UNION ALL SELECT 3, 'ana', 'view', 75
  UNION ALL SELECT 4, 'cy', 'click', NULLIF(0, 0)
) TO 'events.jsonl' (FORMAT json);

-- The records as rows: a record that lacks a value reads as NULL.
SELECT id, name, kind, ms
FROM read_json('events.jsonl')
ORDER BY id;

-- The summary a later step would write to a table: one row per name.
SELECT name, count(*) AS events, max(ms) AS slowest
FROM read_json('events.jsonl')
GROUP BY name
ORDER BY name;
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
id	name	kind	ms
1	ana	click	120
2	bo	view	40
3	ana	view	75
4	cy	click	NULL
name	events	slowest
ana	2	120
bo	1	40
cy	1	NULL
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'events.jsonl' (FORMAT json)` writes JSON Lines and answers one column, `Count`, with the number of rows it wrote (4).
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as `null`; the record reads back with NULL in that column, and `max(ms)` of the group of that record is NULL.
- komira reads newline-delimited JSON with flat values. A file that is one array of records, or records with nested objects, is not read yet: komira-ai/komira#2338.
- This form is partial: the statement that writes the rows to a database table is not there. `probe_native_insert.sql` beside this page tries `INSERT INTO ... SELECT` and must fail with the line in `probe_native_insert.error.txt` (komira-ai/komira#2335). The day it runs, this page's check goes red, and the page and the catalogue status change with it. The Python page writes a SQLite table with `DataFrame.to_sql`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a JSON file into a table?](../14-read-json-file-table/page.md) (rank 14)
- How do I write a DataFrame to a database table? (rank 21)
- How do I flatten nested JSON into columns? (rank 45, gap; no page yet)
- How do I append rows to an existing database table? (rank 88)
