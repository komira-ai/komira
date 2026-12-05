# How do I read many files matching a pattern into one table?

For Parquet, put the pattern in the path: `FROM read_parquet('./sales_*.parquet')` reads every file it matches as one table. For CSV there is no pattern yet: name each file in `read_csv('<file>')` and stack them with `UNION ALL`.

<!-- include example.sql -->
```sql
-- The input files, made by COPY over a query of literal rows: one Parquet
-- file per month, all with the same columns, and a Parquet file that does
-- not match the pattern. The same rows go in CSV files too.
COPY (
  SELECT 1 AS id, 'a' AS name, 25 AS amt
  UNION ALL SELECT 2, 'b', 35
) TO 'sales_jan.parquet' (FORMAT parquet);

COPY (
  SELECT 3 AS id, 'c' AS name, 15 AS amt
  UNION ALL SELECT 4, 'd', 10
) TO 'sales_feb.parquet' (FORMAT parquet);

COPY (
  SELECT 5 AS id, 'e' AS name, 5 AS amt
  UNION ALL SELECT 6, 'f', 45
) TO 'sales_mar.parquet' (FORMAT parquet);

COPY (
  SELECT 9 AS id, 'skip' AS name, 90 AS amt
) TO 'notes.parquet' (FORMAT parquet);

COPY (
  SELECT 1 AS id, 'a' AS name, 25 AS amt
  UNION ALL SELECT 2, 'b', 35
) TO 'sales_jan.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 3 AS id, 'c' AS name, 15 AS amt
  UNION ALL SELECT 4, 'd', 10
) TO 'sales_feb.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 5 AS id, 'e' AS name, 5 AS amt
  UNION ALL SELECT 6, 'f', 45
) TO 'sales_mar.csv' (FORMAT csv, HEADER true);

-- Parquet: the pattern goes in the path, and every file it matches reads as
-- one table. notes.parquet does not match.
SELECT id, name, amt
FROM read_parquet('./sales_*.parquet')
ORDER BY id;

-- The files read as one table, so an aggregate runs over all of them.
SELECT count(*) AS n, sum(amt) AS total
FROM read_parquet('./sales_*.parquet');

-- CSV has no pattern yet: name each file and stack them with UNION ALL.
SELECT id, name, amt
FROM (
  SELECT id, name, amt FROM read_csv('sales_jan.csv')
  UNION ALL SELECT id, name, amt FROM read_csv('sales_feb.csv')
  UNION ALL SELECT id, name, amt FROM read_csv('sales_mar.csv')
) AS months
ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
2
Count
2
Count
2
Count
1
Count
2
Count
2
Count
2
id	name	amt
1	a	25
2	b	35
3	c	15
4	d	10
5	e	5
6	f	45
n	total
6	135
id	name	amt
1	a	25
2	b	35
3	c	15
4	d	10
5	e	5
6	f	45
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

- The input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>' (FORMAT parquet)` or `(FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (2, 2, 2 and 1 for the Parquet files, then 2, 2 and 2 for the CSV files).
- `read_parquet('./sales_*.parquet')` reads every file the pattern matches as one table. `notes.parquet` sits beside them and is not read, because its name does not match. The files must have the same columns in the same types.
- The pattern names its folder, `./`, here the working folder: a pattern with no folder part, `sales_*.parquet`, matches no file today and fails with `PARQUET_GLOB_NO_MATCH`.
- This page shows one pattern in one folder. A pattern over folders, such as `ds/**/*.parquet`, and a `FROM 'sales/*.parquet'` with no `read_parquet`, are described on the Python page of this question.
- CSV and JSON Lines take no pattern today: `read_csv('sales_*.csv')` reads one file, and a pattern fails as a file that cannot be opened. DuckDB reads the whole set: komira-ai/komira#2385. `probe_glob_pattern.sql` beside this page tries that statement and must fail with the line in `probe_glob_pattern.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- `UNION ALL` stacks the rows of the CSV files, one `read_csv` per file. Its rows have no promised order, so the query sorts them.
- `sum(amt)` of an integer column prints as its digits.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- [How do I convert a folder of CSV files to Parquet?](../99-convert-folder-csv-files-parquet/page.md) (rank 99)
