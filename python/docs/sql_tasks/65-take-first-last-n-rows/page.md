# How do I take the first or last N rows?

Sort with `ORDER BY`, then keep N rows with `LIMIT N`; for the last N, sort the other way, and sort the answer back in a subquery to keep the first order.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
COPY (
  SELECT 1 AS id, 'Ana' AS name, 72 AS score
  UNION ALL SELECT 2, 'Bo', 95
  UNION ALL SELECT 3, 'Cy', 60
  UNION ALL SELECT 4, 'Di', 88
  UNION ALL SELECT 5, 'Ed', 79
  UNION ALL SELECT 6, 'Flo', 91
) TO 'scores.csv' (FORMAT csv, HEADER true);

-- The first N: sort, then LIMIT N. Here the three best scores.
SELECT * FROM read_csv('scores.csv') ORDER BY score DESC LIMIT 3;

-- The last N: sort the other way, then LIMIT N; they come out last first.
SELECT * FROM read_csv('scores.csv') ORDER BY id DESC LIMIT 2;

-- The last N in their own order: the same query as a subquery, sorted back.
SELECT * FROM (
  SELECT * FROM read_csv('scores.csv') ORDER BY id DESC LIMIT 2
) ORDER BY id;

-- OFFSET skips rows before LIMIT counts: the third and fourth by id.
SELECT * FROM read_csv('scores.csv') ORDER BY id LIMIT 2 OFFSET 2;

-- A LIMIT past the end gives every row there is, and no error.
SELECT count(*) AS n FROM (SELECT * FROM read_csv('scores.csv') LIMIT 100);
```

Output:

<!-- include expected_output.txt -->
```text
Count
6
id	name	score
2	Bo	95
6	Flo	91
4	Di	88
id	name	score
6	Flo	91
5	Ed	79
id	name	score
5	Ed	79
6	Flo	91
id	name	score
3	Cy	60
4	Di	88
n
6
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'scores.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (6). The file is read in the query, with `read_csv('scores.csv')`.
- A table has no row order of its own, so "first" and "last" mean first and last by a sort. A `LIMIT` with no `ORDER BY` keeps some N rows, not promised to be the same on every run.
- The last N are the first N of the reversed sort, so `ORDER BY id DESC LIMIT 2` answers them last first. To print them in ascending order, put that query in a subquery and sort its answer again, as the third query does.
- `LIMIT n OFFSET k` skips the first `k` rows of the sort and keeps the next `n`: a page of rows.
- A `LIMIT` larger than the row count keeps every row and is no error: the last query counts 6.
- Rows that tie on the sort key at the cut come out in no promised order: add a column to break the ties (`ORDER BY score DESC, id`).
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I get the top N rows per group?](../47-get-top-n-rows-per-group/page.md) (rank 47)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
