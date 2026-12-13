# How do I bulk-load a large file into a database?

Read the file in the query, `read_csv('sales.csv')`, and filter and summarize it there; komira's SQL does not load the rows into a database table yet, which the Python page of this question does with `to_sql`.

<!-- include example.sql -->
```sql
-- A stand-in for a big file: 6 sales rows, id,region,cents, made by COPY.
-- A cents of 0 marks a test row that must not be loaded.
COPY (
  SELECT 1 AS id, 'north' AS region, 120 AS cents
  UNION ALL SELECT 2, 'south', 340
  UNION ALL SELECT 3, 'east', 0
  UNION ALL SELECT 4, 'north', 75
  UNION ALL SELECT 5, 'west', 410
  UNION ALL SELECT 6, 'south', 0
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- The rows a load would write: the test rows are dropped in the query.
SELECT count(*) AS loaded, sum(cents) AS total
FROM read_csv('sales.csv')
WHERE cents > 0;

-- The same rows, summarized by region.
SELECT region, count(*) AS n, sum(cents) AS total
FROM read_csv('sales.csv')
WHERE cents > 0
GROUP BY region
ORDER BY region;
```

Output:

<!-- include expected_output.txt -->
```text
Count
6
loaded	total
4	945
region	n	total
north	2	195
south	1	340
west	1	410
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` answers one column, `Count`, with the number of rows it wrote (6).
- `read_csv('sales.csv')` does not load the file: every query reads it again, so the filter that drops the test rows is in each query.
- This form is partial: the statements that attach a database and insert into it are not there. `probe_native_attach.sql` beside this page tries `ATTACH` and must fail with the line in `probe_native_attach.error.txt` (komira-ai/komira#2335). The day it runs, this page's check goes red, and the page and the catalogue status change with it. The Python page loads the file into a SQLite table with `DataFrame.to_sql`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22)
- How do I write a DataFrame to a database table? (rank 21)
- How do I append rows to an existing database table? (rank 88)
