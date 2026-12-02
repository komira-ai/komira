# How do I write a table to Parquet?

Run `COPY (query) TO 'file.parquet' (FORMAT parquet)`: it writes the query's rows to one Parquet file and answers how many it wrote.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS order_id, 'Ana' AS customer, 120 AS amount
  UNION ALL SELECT 2, 'Bo', 40
  UNION ALL SELECT 3, 'Ana', 75
  UNION ALL SELECT 4, 'Cy', 200
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- COPY writes a query's rows to one Parquet file and answers how many it
-- wrote.
COPY (
  SELECT order_id, customer, amount
  FROM read_csv('orders.csv')
  WHERE amount >= 75
  ORDER BY order_id
) TO 'big_orders.parquet' (FORMAT parquet);

-- Read the file back to check it.
SELECT *
FROM read_parquet('big_orders.parquet')
ORDER BY order_id;

SELECT customer, sum(amount) AS total
FROM read_parquet('big_orders.parquet')
GROUP BY customer
ORDER BY customer;

-- COMPRESSION picks the codec of the file.
COPY (
  SELECT *
  FROM read_parquet('big_orders.parquet')
  WHERE customer = 'Ana'
  ORDER BY order_id
) TO 'ana.parquet' (FORMAT parquet, COMPRESSION zstd);

SELECT *
FROM read_parquet('ana.parquet')
ORDER BY order_id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
Count
3
order_id	customer	amount
1	Ana	120
3	Ana	75
4	Cy	200
customer	total
Ana	195
Cy	200
Count
2
order_id	customer	amount
1	Ana	120
3	Ana	75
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

- `COPY` writes the rows of any query, so it also writes a whole table (`COPY (SELECT * FROM read_csv('orders.csv')) TO ...`). Put an `ORDER BY` in the query when the file's row order matters.
- It answers one row, `Count`, the rows written. The write replaces an existing file.
- `COMPRESSION zstd` in the options picks the codec the file is written with, as in DuckDB.
- SQL has no statement that prints a file, so the example reads each file back with `read_parquet`.
- One file per `COPY`. Add `PARTITION_BY (<columns>)` to write a directory of files partitioned by those columns, as DuckDB does.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes: `sum` of an integer column is a `DECIMAL(38, 0)`, which both print as its digits.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)
