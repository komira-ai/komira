# How do I bucket numeric values into bins?

Label each range with `CASE WHEN ... THEN ... ELSE ... END`, or subtract the remainder (`score - score % 20`) to get bins of equal width, and count the rows of each bin with `GROUP BY`.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS id, 95 AS score
  UNION ALL SELECT 2, 72
  UNION ALL SELECT 3, 58
  UNION ALL SELECT 4, 88
  UNION ALL SELECT 5, 41
  UNION ALL SELECT 6, 79
  UNION ALL SELECT 7, 100
) TO 'scores.csv' (FORMAT csv, HEADER true);

-- CASE WHEN gives each range a label. It takes the first branch that holds,
-- so the highest range comes first.
SELECT id,
  CASE WHEN score >= 90 THEN 'A' WHEN score >= 70 THEN 'B' ELSE 'C' END AS grade
FROM read_csv('scores.csv')
ORDER BY id;

-- Bins of equal width, here 20: score minus its remainder is the bin's start.
SELECT lo, count(*) AS n
FROM (SELECT score - score % 20 AS lo FROM read_csv('scores.csv')) AS b
GROUP BY lo
ORDER BY lo;
```

Output:

<!-- include expected_output.txt -->
```text
Count
7
id	grade
1	A
2	B
3	C
4	B
5	C
6	B
7	A
lo	n
40	2
60	2
80	2
100	1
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'scores.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (7).
- `CASE WHEN` tests its branches in order and takes the first that holds, so write the highest range first. A row that matches none takes the `ELSE` value, or NULL without an `ELSE`; a NULL score matches no `>=` test.
- `score - score % 20` keeps an integer an integer: 95 gives 80, and 100 gives 100, a bin of its own. `/` on two integers answers a `DOUBLE`, so `floor(score / 20) * 20` gives `80.0`, which the Python lines print as `80.0` and the TypeScript lines as `80`; this example prints only integers and strings, so both print the same bytes.
- A bin that no row falls in has no row in the `GROUP BY` result.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
