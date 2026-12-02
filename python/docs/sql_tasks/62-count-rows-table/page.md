# How do I count the rows of a table?

Run `SELECT count(*)`; `count(column)` counts the rows where that column is not NULL, and `GROUP BY` counts per group.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
-- NULLIF(0, 0) is an integer NULL, which COPY writes as an empty field
-- and read_csv reads back as NULL.
COPY (
  SELECT 1 AS id, 'east' AS region, 9 AS score
  UNION ALL SELECT 2, 'west', 7
  UNION ALL SELECT 3, 'east', NULLIF(0, 0)
  UNION ALL SELECT 4, 'north', 5
  UNION ALL SELECT 5, 'west', 8
) TO 'items.csv' (FORMAT csv, HEADER true);

-- count(*) counts rows; count(column) counts the rows where it is not NULL.
SELECT count(*) AS n, count(score) AS scored
FROM read_csv('items.csv');

-- Per group: GROUP BY and count(*), sorted by the key.
SELECT region, count(*) AS n
FROM read_csv('items.csv')
GROUP BY region
ORDER BY region;

-- The rows that pass a filter: no row passes, and the count is one row, 0.
SELECT count(*) AS n
FROM read_csv('items.csv')
WHERE score > 100;
```

Output:

<!-- include expected_output.txt -->
```text
Count
5
n	scored
5	4
region	n
east	2
north	1
west	2
n
0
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'items.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5). Item 3's score is `NULLIF(0, 0)`, an integer NULL, which COPY writes as an empty field and `read_csv` reads back as NULL.
- `count(*)` counts every row; `count(score)` skips the rows where `score` is NULL, so the two differ when a column has gaps: 5 and 4 here.
- A count with no `GROUP BY` is always one row. When no row passes the `WHERE`, that row holds 0, never NULL and never no row.
- Per group, `GROUP BY region` with `count(*)` gives one row per region that occurs; a region with no rows has no row.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I get the distinct values of a column?](../63-get-distinct-values-column/page.md) (rank 63)
