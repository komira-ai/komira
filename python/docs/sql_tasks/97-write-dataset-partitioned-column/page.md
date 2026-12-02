# How do I write a dataset partitioned by a column?

Add `PARTITION_BY (<columns>)` to a `COPY`: it writes one `column=value` directory per distinct value, one file in each, and answers how many rows it wrote.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 120 AS amount, 2027 AS year, 1 AS month
  UNION ALL SELECT 2, 40, 2027, 2
  UNION ALL SELECT 3, 75, 2028, 1
  UNION ALL SELECT 4, 200, 2027, 1
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- PARTITION_BY writes one directory per (year, month) pair, with one file in
-- each, and answers how many rows it wrote.
COPY (
  SELECT order_id, amount, year, month
  FROM read_csv('sales.csv')
  ORDER BY order_id
) TO 'sales_by_month' (FORMAT parquet, PARTITION_BY (year, month));

-- The files, named relative to the directory: each one is read by its path,
-- and holds the rows of its (year, month) pair.
SELECT file, n
FROM (
  SELECT 'year=2027/month=1/data_0.parquet' AS file, count(*) AS n
  FROM read_parquet('sales_by_month/year=2027/month=1/data_0.parquet')
  UNION ALL SELECT 'year=2027/month=2/data_0.parquet', count(*)
  FROM read_parquet('sales_by_month/year=2027/month=2/data_0.parquet')
  UNION ALL SELECT 'year=2028/month=1/data_0.parquet', count(*)
  FROM read_parquet('sales_by_month/year=2028/month=1/data_0.parquet')
) AS files
ORDER BY file;

-- Read the tree back: the year and month directories become columns again.
SELECT order_id, amount, year, month
FROM read_parquet('sales_by_month/**/*.parquet', hive_partitioning = true)
ORDER BY order_id;

-- A WHERE on a partition column reads only the matching directory.
SELECT order_id
FROM read_parquet('sales_by_month/**/*.parquet', hive_partitioning = true)
WHERE year = 2027 AND month = 1
ORDER BY order_id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
Count
4
file	n
year=2027/month=1/data_0.parquet	2
year=2027/month=2/data_0.parquet	1
year=2028/month=1/data_0.parquet	1
order_id	amount	year	month
1	120	2027	1
2	40	2027	2
3	75	2028	1
4	200	2027	1
order_id
1
4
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

- The input file is made in the example itself, with `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)`, which answers one column, `Count`, with the number of rows it wrote (4).
- The tree is the one DuckDB's `COPY ... PARTITION_BY` writes: one directory level per listed column, in the list's order, `column=value`, and one file per directory named `data_0.parquet`. `PARTITION_BY year` without parentheses names one column.
- The partition columns are not stored in the files; a reader takes them from the directory names, with Hive partitioning (`read_parquet('<dir>/**/*.parquet', hive_partitioning = true)`).
- The target must not exist or be an empty directory, and its parent directory must exist. A target that is a file or holds anything is refused with `COPY_TARGET_EXISTS`, and `OVERWRITE`, `OVERWRITE_OR_IGNORE`, `APPEND`, `WRITE_PARTITION_COLUMNS`, `FILE_SIZE_BYTES`, `PER_THREAD_OUTPUT` and `FILENAME_PATTERN` are refused by name.
- A partition column may be an integer, a boolean, a string, a date or a decimal. A float, timestamp or other column is refused with `COPY_TYPE_UNSUPPORTED` before anything is written.
- SQL has no statement that lists a directory, so the example reads each file of the tree by its path, which shows where `COPY` put it.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- [How do I read a partitioned dataset and skip partitions you do not need?](../98-read-partitioned-dataset-skip-partitions-need/page.md) (rank 98)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
