# How do I look at the first rows, row count and columns of a dataset?

Count the rows with `count(*)`, take the first rows with `ORDER BY ... LIMIT n`, and read the column names from a `LIMIT 0` query over the file.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows. The last
-- fare is missing: NULLIF(0, 0) is an integer NULL, which COPY writes as
-- an empty field.
COPY (
  SELECT 1 AS id, 'Oslo' AS city, 3 AS km, 12 AS fare
  UNION ALL SELECT 2, 'Lima', 8, 20
  UNION ALL SELECT 3, 'Oslo', 5, 7
  UNION ALL SELECT 4, 'Rome', 2, 30
  UNION ALL SELECT 5, 'Lima', 11, NULLIF(0, 0)
) TO 'trips.csv' (FORMAT csv, HEADER true);

-- The row count: count(*) counts the rows. read_csv reads the file in
-- the query itself.
SELECT count(*) AS n FROM read_csv('trips.csv');

-- The first rows: ORDER BY with LIMIT. Without ORDER BY, LIMIT returns
-- some rows, not the first ones.
SELECT * FROM read_csv('trips.csv') ORDER BY id LIMIT 2;

-- The columns: LIMIT 0 returns no rows, and the result still names the
-- columns of the file.
SELECT * FROM read_csv('trips.csv') LIMIT 0;

-- count(column) counts the values that are not NULL, so it shows the
-- missing fare.
SELECT count(*) AS rows_total, count(fare) AS fare_values
FROM read_csv('trips.csv');
```

Output:

<!-- include expected_output.txt -->
```text
Count
5
n
5
id	city	km	fare
1	Oslo	3	12
2	Lima	8	20
id	city	km	fare
rows_total	fare_values
5	4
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'trips.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5).
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- The CSV file is read in the query, with `read_csv('<file>')`.
- `count(*)` counts the rows. `count(fare)` counts the values that are not NULL, so it shows the missing fare: 4 values in 5 rows.
- `LIMIT` with no `ORDER BY` returns some rows, not the first ones. Sort first, with keys that leave no ties among the rows you keep.
- `SELECT * FROM read_csv('trips.csv') LIMIT 0` returns no rows, so the output is the line of column names alone.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes. A float would print as `7.0` in Python and `7` in JavaScript, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's numbers are whole.
- `DESCRIBE` fails with a syntax error today; the `LIMIT 0` query gives the column names. A column's type is not printed: `typeof` is refused by name today.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
