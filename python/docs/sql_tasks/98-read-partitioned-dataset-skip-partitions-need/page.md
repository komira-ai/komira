# How do I read a partitioned dataset and skip partitions you do not need?

Name the glob in `read_parquet('<dir>/**/*.parquet', hive_partitioning = true)`: the `key=value` directories become columns, and a `WHERE` on one of them leaves the other directories unread.

<!-- include example.sql -->
```sql
-- A Hive-partitioned dataset, made by COPY over a query of literal rows:
-- PARTITION_BY writes one directory per yr and region (sales/yr=2028/
-- region=east/ and so on), each holding one Parquet file.
COPY (
  SELECT 1 AS order_id, 120 AS amount, 2028 AS yr, 'east' AS region
  UNION ALL SELECT 2, 80, 2028, 'east'
  UNION ALL SELECT 3, 45, 2028, 'west'
  UNION ALL SELECT 4, 200, 2029, 'east'
  UNION ALL SELECT 5, 150, 2029, 'east'
  UNION ALL SELECT 6, 60, 2029, 'west'
) TO 'sales' (FORMAT parquet, PARTITION_BY (yr, region));

-- The glob finds every file; yr and region become columns. A WHERE on a
-- partition column keeps only the matching directories.
SELECT order_id, yr, region
FROM read_parquet('sales/**/*.parquet', hive_partitioning = true)
WHERE yr = 2029
ORDER BY order_id;

SELECT region, count(*) AS n
FROM read_parquet('sales/**/*.parquet', hive_partitioning = true)
WHERE yr = 2029
GROUP BY region
ORDER BY region;

-- Every file, with no WHERE.
SELECT order_id, region
FROM read_parquet('sales/**/*.parquet', hive_partitioning = true)
ORDER BY order_id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
6
order_id	yr	region
4	2029	east
5	2029	east
6	2029	west
region	n
east	2
west	1
order_id	region
1	east
2	east
3	west
4	east
5	east
6	west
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

- The dataset is made in the example itself: `COPY (<query of literal rows>) TO 'sales' (FORMAT parquet, PARTITION_BY (yr, region))` writes one directory per `yr` and `region` and answers one column, `Count`, with the number of rows it wrote (6).
- The partition columns (`yr`, `region`) come after the data columns, typed from their values: whole numbers as integers, dates as dates, timestamps as timestamps, other text as strings.
- A glob such as `sales/yr=2029/*/*.parquet` reads one partition's directories alone; `hive_partitioning = false` leaves the key columns out.
- A glob that matches no file, and files whose schemas differ, are refused by name.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- How do I read Parquet or CSV files from S3? (rank 31)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)
