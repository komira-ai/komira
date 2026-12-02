# How do I cross-tabulate two columns?

Count the rows per pair of values with `PIVOT (count(*) FOR priority IN ('high', 'low'))`, or with one `count(CASE WHEN ...)` per column; `GROUP BY` both columns gives the long form. The `PIVOT` statement that finds the columns in the data is not served yet.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: one row per
-- ticket. No api ticket is high, and no data ticket is low.
COPY (
  SELECT 'web' AS team, 'high' AS priority
  UNION ALL SELECT 'web', 'low'
  UNION ALL SELECT 'web', 'high'
  UNION ALL SELECT 'api', 'low'
  UNION ALL SELECT 'api', 'low'
  UNION ALL SELECT 'data', 'high'
) TO 'tickets.csv' (FORMAT csv, HEADER true);

-- PIVOT with count: one row per team, one column per listed priority. A pair
-- that never occurs counts 0.
SELECT *
FROM read_csv('tickets.csv') PIVOT (count(*) FOR priority IN ('high', 'low'))
ORDER BY team;

-- The same table by hand, one count(CASE WHEN ...) per column, with each
-- team's total beside it.
SELECT team,
  count(CASE WHEN priority = 'high' THEN 1 END) AS high,
  count(CASE WHEN priority = 'low' THEN 1 END) AS low,
  count(*) AS total
FROM read_csv('tickets.csv')
GROUP BY team
ORDER BY team;

-- The long form: one row per pair that occurs.
SELECT team, priority, count(*) AS n
FROM read_csv('tickets.csv')
GROUP BY team, priority
ORDER BY team, priority;
```

Output:

<!-- include expected_output.txt -->
```text
Count
6
team	high	low
api	0	2
data	1	0
web	2	1
team	high	low	total
api	0	2	2
data	1	0	1
web	2	1	3
team	priority	n
api	low	2
data	high	1
web	high	2
web	low	1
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'tickets.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (6).
- `PIVOT (count(*) ...)` groups by every column it does not name, here `team`, and counts the rows of each pair. A pair that never occurs counts 0 (api has no `high`, data no `low`).
- `count(CASE WHEN ... THEN 1 END)` counts only the rows where the condition holds, because `CASE` without `ELSE` gives NULL and `count` skips NULL. `count(*)` beside them is each team's total.
- The values of the second column are written out in the query, after `IN` or in each `CASE`; a value not written adds no column. The long form lists only the pairs that occur, and needs no list.
- This form is partial: the `PIVOT` statement, `PIVOT read_csv('tickets.csv') ON priority USING count(*)`, whose new columns are the values found in the data, is refused by name today (komira-ai/komira#2606). `probe_pivot_statement.sql` beside this page tries it and must fail with the line in `probe_pivot_statement.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- `count()` is a `BIGINT`; the Python lines and the TypeScript lines print it as its digits.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
