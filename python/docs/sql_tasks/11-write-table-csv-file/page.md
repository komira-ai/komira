# How do I write a table to a CSV file?

Run `COPY (query) TO 'out.csv' (FORMAT csv, HEADER true)`: it writes the query's rows to the file and answers how many it wrote.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
-- NULLIF(0, 0) is an integer NULL, which COPY writes as an empty cell.
COPY (
  SELECT 1 AS id, 'north' AS region, 2 AS qty, 25 AS amount
  UNION ALL SELECT 2, 'south', 5, NULLIF(0, 0)
  UNION ALL SELECT 3, 'north', 3, 45
  UNION ALL SELECT 4, 'east', 1, 10
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- COPY writes a query's rows to a CSV file and answers how many it wrote.
COPY (
  SELECT id, region, amount
  FROM read_csv('sales.csv')
  WHERE region <> 'east'
  ORDER BY id
) TO 'out.csv' (FORMAT csv, HEADER true);

-- SQL cannot print a file's text, so read the file back.
SELECT id, region, amount
FROM read_csv('out.csv')
ORDER BY id;

-- Any query can be written: here the totals of each region.
COPY (
  SELECT region, sum(qty) AS qty
  FROM read_csv('sales.csv')
  GROUP BY region
  ORDER BY region
) TO 'totals.csv' (FORMAT csv, HEADER true);

SELECT region, qty
FROM read_csv('totals.csv')
ORDER BY region;
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
Count
3
id	region	amount
1	north	25
2	south	NULL
3	north	45
Count
3
region	qty
east	1
north	5
south	5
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (4).
- `COPY (query) TO 'file' (FORMAT csv, HEADER true)` writes the rows of any query: a header row, `,` between cells, an integer NULL as an empty cell, and a string quoted only when it needs it. It answers one row, `Count`, the rows written (3 for `out.csv`). The write replaces an existing file.
- SQL has no statement that prints a file's text, so the example reads each file back with `read_csv`, which gives the cells as columns again: the empty cell of `out.csv` reads back as NULL.
- The destination is a local path. A path ending in `.csv` needs no `FORMAT`; a name with no known extension is refused by name (`COPY_FORMAT_NOT_INFERRED`). A `.gz` or `.zst` name, or `COMPRESSION gzip` or `zstd`, writes a compressed file.
- The CSV options of `COPY` are DuckDB's: `DELIMITER` (also `DELIM` and `SEP`), `QUOTE`, `ESCAPE`, `NULL` (also `NULLSTR`), `HEADER true` or `false` (bare `HEADER` is true), `DATEFORMAT` and `TIMESTAMPFORMAT`, beside `FORMAT`, `COMPRESSION`, `COMPRESSION_LEVEL`, `ARRAY` and `PARTITION_BY`. `(FORMAT csv, DELIMITER '|', HEADER false, NULL 'NA')` writes the bytes DuckDB writes for the same options; a value DuckDB refuses, or one this engine does not write (a delimiter of more than one byte), is refused by name.
- `NULLIF(0, 0)` is an integer NULL. A bare `NULL` in a `SELECT` list is refused by name today, so the example's file holds no missing text value.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- How do I turn a query result into pandas, polars or Arrow? (rank 33)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)
