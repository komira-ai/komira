# How do I count how many times each value appears?

Group by the column and count the rows: `SELECT city, count(*) AS n FROM read_csv('visits.csv') GROUP BY city ORDER BY n DESC, city` gives one row per value with its count.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS visit_id, 'Oslo' AS city
  UNION ALL SELECT 2, 'Lima'
  UNION ALL SELECT 3, 'Oslo'
  UNION ALL SELECT 4, 'Pune'
  UNION ALL SELECT 5, 'Lima'
  UNION ALL SELECT 6, 'Oslo'
  UNION ALL SELECT 7, 'Rome'
) TO 'visits.csv' (FORMAT csv, HEADER true);

-- GROUP BY the column, count(*) the rows. Pune and Rome both appear once,
-- so the city is a second sort key and the order is fixed.
SELECT city, count(*) AS n
FROM read_csv('visits.csv')
GROUP BY city
ORDER BY n DESC, city;

-- count(*) counts every row, and count(DISTINCT city) the values.
SELECT count(*) AS visits, count(DISTINCT city) AS cities
FROM read_csv('visits.csv');
```

Output:

<!-- include expected_output.txt -->
```text
Count
7
city	n
Oslo	3
Lima	2
Pune	1
Rome	1
visits	cities
7	4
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'visits.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (7). The CSV file is read in the query, with `read_csv('visits.csv')`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes. `count(*)` and `count(DISTINCT city)` are `BIGINT`, so no `CAST` to text is needed.
- No `GROUP BY` promises a row order, so the query sorts. Rows with the same count have no promised order among themselves, so the city is a second sort key, as the example does: Pune and Rome both appear once.
- `count(*)` counts every row of a group, and `count(DISTINCT city)` the distinct values, as the second query shows. `count(city)` counts the rows where `city` is not NULL.
- `GROUP BY` counts NULL as a value of its own, so a row with no city appears as one group with a `NULL` city.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- How do I remove duplicate rows? (rank 13)
- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
