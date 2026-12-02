# How do I convert a folder of CSV files to Parquet?

Run `COPY (SELECT * FROM read_csv('<file>.csv')) TO '<file>.parquet' (FORMAT parquet)` for each CSV file of the folder: each writes one Parquet file and answers how many rows it wrote. Reading the whole folder with one pattern is not possible yet.

<!-- include example.sql -->
```sql
-- CSV files with the same columns, made by COPY over a query of literal
-- rows. SQL makes no folder, so the files sit in the working folder.
COPY (
  SELECT 1 AS order_id, 'apple' AS item, 3 AS qty
  UNION ALL SELECT 2, 'pear', 5
) TO 'jan.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 3 AS order_id, 'apple' AS item, 2 AS qty
  UNION ALL SELECT 4, 'fig', 7
  UNION ALL SELECT 5, 'pear', 1
) TO 'feb.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 6 AS order_id, 'fig' AS item, 4 AS qty
) TO 'mar.csv' (FORMAT csv, HEADER true);

-- One Parquet file per CSV file: COPY writes the rows read_csv reads, and
-- answers how many it wrote.
COPY (SELECT * FROM read_csv('feb.csv')) TO 'feb.parquet' (FORMAT parquet);

COPY (SELECT * FROM read_csv('jan.csv')) TO 'jan.parquet' (FORMAT parquet);

COPY (SELECT * FROM read_csv('mar.csv')) TO 'mar.parquet' (FORMAT parquet);

-- Read one of the new files back.
SELECT *
FROM read_parquet('feb.parquet')
ORDER BY order_id;

-- The new files read as one table through a pattern.
SELECT count(*) AS n, sum(qty) AS qty
FROM read_parquet('./*.parquet');
```

Output:

<!-- include expected_output.txt -->
```text
Count
2
Count
3
Count
1
Count
3
Count
2
Count
1
order_id	item	qty
3	apple	2
4	fig	7
5	pear	1
n	qty
6	22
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

- The CSV files are made in the example itself, each with `COPY (<query of literal rows>) TO '<file>' (FORMAT csv, HEADER true)` (2, 3 and 1 rows). SQL makes no directory, so the folder is the working folder.
- The column names and types come from the CSV file (`read_csv` infers them from the start of the file), and the Parquet file keeps them.
- SQL has no loop and no statement that lists a folder, so the example names each file, one `COPY` per file. `COPY ... TO` takes `COMPRESSION` (for example `zstd` or `snappy`) beside `FORMAT parquet`.
- The new Parquet files read as one table through a pattern, `read_parquet('./*.parquet')`; a pattern with no folder part matches no file today.
- `read_csv` takes no pattern today, so the folder cannot be read in one statement: `read_csv('./*.csv')` fails as a file that cannot be opened. DuckDB reads the whole set: komira-ai/komira#2385. `probe_csv_pattern.sql` beside this page tries that statement and must fail with the line in `probe_csv_pattern.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- `sum(qty)` of an integer column prints as its digits.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
