# How do I read a CSV with an odd delimiter, no header or extra lines?

Name the delimiter, `read_csv('<file>', delim = '|')`, and read a file with no header line with `read_csv('<file>', header = false)`. Lines to skip above the header are not read yet.

<!-- include example.sql -->
```sql
-- A pipe-separated file and a semicolon-separated one, each with a header
-- line, made by COPY over a query of literal rows: DELIMITER names the
-- character written between the cells.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 3 AS qty
  UNION ALL SELECT 2, 'Bo', 5
) TO 'orders.psv' (FORMAT csv, DELIMITER '|', HEADER true);

COPY (
  SELECT 3 AS id, 'Cy' AS name, 7 AS qty
  UNION ALL SELECT 4, 'Di', 2
) TO 'orders_eu.csv' (FORMAT csv, DELIMITER ';', HEADER true);

-- read_csv takes the delimiter as delim.
SELECT *
FROM read_csv('orders.psv', delim = '|')
ORDER BY id;

SELECT *
FROM read_csv('orders_eu.csv', delim = ';')
ORDER BY id;

-- No header line: HEADER false writes none, and header = false reads every
-- line as a row, the columns named column0, column1, ... as DuckDB names
-- them.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 3 AS qty
  UNION ALL SELECT 2, 'Bo, Jr.', 5
) TO 'scores.csv' (FORMAT csv, HEADER false);

SELECT *
FROM read_csv('scores.csv', header = false)
ORDER BY column0;
```

Output:

<!-- include expected_output.txt -->
```text
Count
2
Count
2
id	name	qty
1	Ana	3
2	Bo	5
id	name	qty
3	Cy	7
4	Di	2
Count
2
column0	column1	column2
1	Ana	3
2	Bo, Jr.	5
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

- The input files are made in the example itself, each with `COPY (<query of literal rows>) TO '<file>' (FORMAT csv, ...)`, which answers one column, `Count`, with the number of rows it wrote. `DELIMITER` is the character `COPY` writes between the cells, and `HEADER false` writes no header line; a cell that holds the delimiter is quoted (`"Bo, Jr."`).
- A delimiter is one ASCII character: `|`, `;`, a tab, or any other single ASCII character.
- A file with no header line: `read_csv('<file>', header = false)` reads every line as a row, and names the columns `column0`, `column1`, ... as DuckDB does (with eleven or more columns the index is padded to the same width: `column00`, `column01`, ..., `column10`).
- Skipping lines above the header (DuckDB's `skip`) is not read yet: `read_csv` refuses the `skip` option by name rather than ignore it. `probe_skip_lines.sql` beside this page tries it and must fail with the line in `probe_skip_lines.error.txt`. komira-ai/komira#2365 tracks it. The day the probe runs to the end, this page's check goes red, and the page and the catalogue status change with it.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I run SQL on a CSV or Parquet file (or a DataFrame)?](../37-run-sql-csv-parquet-file/page.md) (rank 37)
- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
