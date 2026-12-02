# How do I rank rows within a group?

Use `RANK()`, `DENSE_RANK()` or `ROW_NUMBER()` with `OVER (PARTITION BY group ORDER BY ...)`: each row gets its place within its group.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows. ana and bo tie
-- in north.
COPY (
  SELECT 'ana' AS rep, 'north' AS region, 100 AS amount
  UNION ALL SELECT 'bo', 'north', 100
  UNION ALL SELECT 'cy', 'north', 70
  UNION ALL SELECT 'di', 'south', 90
  UNION ALL SELECT 'ed', 'south', 40
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- Window functions over a partition. RANK leaves a gap after a tie,
-- DENSE_RANK does not, ROW_NUMBER numbers the rows without ties, so rep
-- breaks the tie to make its numbers fixed.
SELECT region, rep, amount,
  RANK() OVER (PARTITION BY region ORDER BY amount DESC) AS rnk,
  DENSE_RANK() OVER (PARTITION BY region ORDER BY amount DESC) AS dense,
  ROW_NUMBER() OVER (PARTITION BY region ORDER BY amount DESC, rep) AS rn
FROM read_csv('sales.csv')
ORDER BY region, rn;

-- Without PARTITION BY, one ranking over every row.
SELECT rep, region, amount,
  RANK() OVER (ORDER BY amount DESC) AS overall
FROM read_csv('sales.csv')
ORDER BY overall, rep;

-- Keep the best rank of each region: the rank is computed in a subquery and
-- filtered in the outer WHERE. Both north reps tie at rank 1.
SELECT region, rep, amount
FROM (
  SELECT region, rep, amount,
    RANK() OVER (PARTITION BY region ORDER BY amount DESC) AS rnk
  FROM read_csv('sales.csv')
) AS ranked
WHERE rnk = 1
ORDER BY region, rep;
```

Output:

<!-- include expected_output.txt -->
```text
Count
5
region	rep	amount	rnk	dense	rn
north	ana	100	1	1	1
north	bo	100	1	1	2
north	cy	70	3	2	3
south	di	90	1	1	1
south	ed	40	2	2	2
rep	region	amount	overall
ana	north	100	1
bo	north	100	1
di	south	90	3
cy	north	70	4
ed	south	40	5
region	rep	amount
north	ana	100
north	bo	100
south	di	90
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5).
- `RANK` gives tied rows the same rank and skips the ranks after them (1, 1, 3); `DENSE_RANK` does not skip (1, 1, 2); `ROW_NUMBER` gives every row its own number. Rows that tie in the window's `ORDER BY` get their row numbers in no promised order, so add a tie-breaker to it, as `ORDER BY amount DESC, rep` does.
- `ORDER BY amount DESC` inside `OVER` ranks the largest value first. It does not sort the result: the query's own `ORDER BY` does.
- Without `PARTITION BY`, the window is every row, and the rank is over the whole table: `di` is third overall but first in `south`.
- A window function cannot sit in `WHERE`, which runs before it. To keep only some ranks, compute the rank in a subquery and filter it in the outer `WHERE`, as the third query does: rank 1 keeps both north reps, since they tie.
- A named window (`OVER w` with a `WINDOW` clause) is refused: write the window inline in each `OVER (...)`.
- The ranks are integers, so the Python lines and the TypeScript lines print the same bytes.

## Related

- How do I get the top N rows per group? (rank 47)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
