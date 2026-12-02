# How do I run SQL on a CSV or Parquet file (or a DataFrame)?

Name the file in the query: its path in `FROM 'sales.csv'`, or `read_csv('<file>')` and `read_parquet('<file>')`. A CSV file and a Parquet file join in one query, and `WITH` names a table that is no file.

<!-- include example.sql -->
```sql
-- A CSV file and a Parquet file to query, made by COPY over a query of
-- literal rows.
COPY (
  SELECT 1 AS id, 'east' AS region, 120 AS amount
  UNION ALL SELECT 2, 'west', 80
  UNION ALL SELECT 3, 'east', 45
  UNION ALL SELECT 4, 'north', 200
  UNION ALL SELECT 5, 'west', 150
) TO 'sales.csv' (FORMAT csv, HEADER true);

COPY (
  SELECT 'east' AS region, 100 AS target
  UNION ALL SELECT 'west', 100
  UNION ALL SELECT 'north', 150
) TO 'targets.parquet' (FORMAT parquet);

-- The file's name in FROM: the reader is chosen by its extension.
SELECT region, count(*) AS orders, min(amount) AS smallest, max(amount) AS biggest
FROM 'sales.csv'
GROUP BY region
ORDER BY region;

-- read_parquet and read_csv name the reader.
SELECT * FROM read_parquet('targets.parquet') ORDER BY region;

-- A CSV file joined with a Parquet file, in one query.
SELECT s.id AS id, s.region AS region, s.amount AS amount, t.target AS target
FROM read_csv('sales.csv') AS s JOIN read_parquet('targets.parquet') AS t
  ON s.region = t.region
WHERE s.amount > t.target
ORDER BY s.id;

-- A table that is no file: WITH names a query, and the next query reads it.
WITH big AS (
  SELECT id, amount FROM 'sales.csv' WHERE amount > 100
)
SELECT id, amount FROM big ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
5
Count
3
region	orders	smallest	biggest
east	2	45	120
north	1	200	200
west	2	80	150
region	target
east	100
north	150
west	100
id	region	amount	target
1	east	120	100
4	north	200	150
5	west	150	100
id	amount
1	120
4	200
5	150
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

- The two input files are made in the example itself: `COPY (<query of literal rows>) TO '<file>'` writes a CSV file with `(FORMAT csv, HEADER true)` and a Parquet file with `(FORMAT parquet)`, and answers one column, `Count`, with the number of rows it wrote (5 and 3).
- `FROM '<path>'` picks the reader from the extension (`.csv`, `.parquet`, `.json`, `.jsonl` or `.ndjson`; any other extension, such as `.tsv` or `.csv.gz`, is refused by name, so spell the reader out). `read_csv('<path>')`, `read_parquet('<path>')` and `read_json('<path>')` say the same by name; `read_parquet` also takes a pattern of many files (rank 19).
- A DataFrame is an object of an SDK, which SQL text cannot name. The Python example registers one with `Session.register(name, obj)` and then names it in the query; in SQL, a table that is no file is a query of its own, which `WITH` names, as the last statement does.
- The Python example also prints the average amount of each region. `avg` answers a float, which Python prints as `82.5` and `200.0` and JavaScript as `82.5` and `200`, so this example prints `min` and `max`, which answer an integer: every value it prints is an integer or a string, and the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- How do I write a table to Parquet? (rank 27)
