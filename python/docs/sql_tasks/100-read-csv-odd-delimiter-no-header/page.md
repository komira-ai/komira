# How do I read a CSV with an odd delimiter, no header or extra lines?

Name the delimiter, `read_csv('<file>', delim = '|')`, read a file with no header line with `read_csv('<file>', header = false)`, and skip the lines above the header with `read_csv('<file>', skip = n)`.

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

-- Lines above the header: the file's first line is a note. DELIMITER '|'
-- writes each line's one cell as it is, commas and all, and skip = 1 drops
-- the note, so the next line holds the column names.
COPY (
  SELECT line
  FROM (
    SELECT 1 AS k, 'exported by the till' AS line
    UNION ALL SELECT 2, 'id,name'
    UNION ALL SELECT 3, '1,Ana'
    UNION ALL SELECT 4, '2,Bo'
  ) AS lines
  ORDER BY k
) TO 'notes.csv' (FORMAT csv, DELIMITER '|', HEADER false);

SELECT *
FROM read_csv('notes.csv', skip = 1)
ORDER BY id;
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
Count
4
id	name
1	Ana
2	Bo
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
- Lines above the header: `read_csv('<file>', skip = n)` skips the first `n` lines, as DuckDB's `skip` does, and the next line holds the column names (or the first record, with `header = false`). A skipped line ends at a line feed, a carriage return plus line feed, or a lone carriage return, and a quote in it does not open a field. A negative `skip` is refused, and a `skip` that leaves no line to read is refused with `CSV_SKIP_PAST_END`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I run SQL on a CSV or Parquet file (or a DataFrame)?](../37-run-sql-csv-parquet-file/page.md) (rank 37)
- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
