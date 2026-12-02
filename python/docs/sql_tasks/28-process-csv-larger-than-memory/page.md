# How do I process a CSV that does not fit in memory?

Read the file in the query and put the filter and the aggregate there too: `SELECT city, count(*) AS n, sum(amount) AS total FROM read_csv('sales.csv') WHERE amount >= 10 GROUP BY city` runs in the engine, and only the small answer comes back. Memory use on a file larger than memory was not measured here.

<!-- include example.sql -->
```sql
-- A stand-in for a big file: 5000 sales rows, id,city,amount, made by COPY.
-- First the digits 0 to 9, from a query of literal rows.
COPY (
  SELECT 0 AS v UNION ALL SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 3
  UNION ALL SELECT 4 UNION ALL SELECT 5 UNION ALL SELECT 6
  UNION ALL SELECT 7 UNION ALL SELECT 8 UNION ALL SELECT 9
) TO 'digits.csv' (FORMAT csv, HEADER true);

-- Four copies of the digits crossed make the numbers 1 to 10000, and WHERE
-- keeps the first 5000.
COPY (
  SELECT id,
    CASE id % 3 WHEN 0 THEN 'Oslo' WHEN 1 THEN 'Lima' ELSE 'Pune' END AS city,
    id % 50 AS amount
  FROM (
    SELECT a.v * 1000 + b.v * 100 + c.v * 10 + d.v + 1 AS id
    FROM read_csv('digits.csv') AS a CROSS JOIN read_csv('digits.csv') AS b
      CROSS JOIN read_csv('digits.csv') AS c CROSS JOIN read_csv('digits.csv') AS d
  ) AS n
  WHERE id <= 5000
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- Every query reads the file: the filter and the group-by run in the
-- engine, and only the small answer comes back.
SELECT city, count(*) AS n, sum(amount) AS total
FROM read_csv('sales.csv')
WHERE amount >= 10
GROUP BY city
ORDER BY city;

-- The rows a later step would read, counted and summed in the query
-- instead of brought back.
SELECT count(*) AS rows_seen, sum(amount) AS amount_sum
FROM read_csv('sales.csv')
WHERE amount >= 40;
```

Output:

<!-- include expected_output.txt -->
```text
Count
10
Count
5000
city	n	total
Lima	1334	39353
Oslo	1333	39330
Pune	1333	39317
rows_seen	amount_sum
1000	44500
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

- The input files are made in the example itself: `COPY (<query>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes a file and answers one column, `Count`, with the number of rows it wrote: 10 for `digits.csv`, then 5000 for `sales.csv`, made by crossing four copies of the digits.
- The digits go through a file before the arithmetic: the integer literals of a query of literal rows are 32-bit, and an arithmetic operator over two 32-bit columns fails at the execute step today (`unsupported column types for binary op: int32 and int32`). `read_csv` reads them back as 64-bit integers.
- `read_csv('sales.csv')` does not load the file: every query reads it again. Put the filter and the aggregate in the query, so that only the answer leaves the engine; the second query counts and sums the rows instead of bringing them back.
- `sum(amount)` of an integer column prints as its digits.
- The cap on the memory a query may use is an option of the session in each SDK (`komira.Session(memory_limit=<bytes>)` in Python, `new Session({ memoryLimit })` in TypeScript); a query that needs more is refused instead of exhausting the machine. SQL text cannot set it: DuckDB's `SET memory_limit = '1GB'` is a syntax error in komira today (komira-ai/komira#2592). `probe_memory_limit.sql` beside this page tries it and must fail with the line in `probe_memory_limit.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- Reading a big answer batch by batch is a call of the SDK that runs the statements, not of the SQL: see the Python and TypeScript pages of this question.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- The example writes a 5000-row file so that it runs in the check; the same statements are what you would write for a larger file.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
- How do I write a table to Parquet? (rank 27)
- How do I run SQL on a CSV or Parquet file (or a DataFrame)? (rank 37)
