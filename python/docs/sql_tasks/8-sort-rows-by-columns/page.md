# How do I sort rows by one or more columns?

Name the keys in `ORDER BY`, each with `DESC` where it should run downwards: `ORDER BY team, score DESC` sorts by team, then by score from high to low within each team.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows. Cy has no
-- score: NULLIF(0, 0) is an integer NULL, which COPY writes as an empty
-- field and read_csv reads back as NULL.
COPY (
  SELECT 'Ana' AS name, 'red' AS team, 9 AS score
  UNION ALL SELECT 'Bo', 'blue', 7
  UNION ALL SELECT 'Cy', 'red', NULLIF(0, 0)
  UNION ALL SELECT 'Di', 'blue', 9
  UNION ALL SELECT 'Ed', 'red', 7
  UNION ALL SELECT 'Flo', 'blue', 5
) TO 'scores.csv' (FORMAT csv, HEADER true);

-- ORDER BY lists the keys, each with its own direction. A NULL sorts last
-- in both directions unless the key says NULLS FIRST.
SELECT name, team, score
FROM read_csv('scores.csv')
ORDER BY team, score DESC;

-- NULLS FIRST moves the NULL score to the front, and name breaks the tie
-- between rows with the same score.
SELECT name, score
FROM read_csv('scores.csv')
ORDER BY score DESC NULLS FIRST, name;

-- Directions mix freely: team downwards, then score upwards, then name.
SELECT name, team, score
FROM read_csv('scores.csv')
ORDER BY team DESC, score, name;
```

Output:

<!-- include expected_output.txt -->
```text
Count
6
name	team	score
Di	blue	9
Bo	blue	7
Flo	blue	5
Ana	red	9
Ed	red	7
Cy	red	NULL
name	score
Cy	NULL
Ana	9
Di	9
Bo	7
Ed	7
Flo	5
name	team	score
Ed	red	7
Ana	red	9
Cy	red	NULL
Flo	blue	5
Bo	blue	7
Di	blue	9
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'scores.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (6). Cy's score is `NULLIF(0, 0)`, an integer NULL, so it is an empty field in the file and reads back as `NULL`; a bare `NULL` in a `SELECT` list is refused by name today. The CSV file is read in the query, with `read_csv('scores.csv')`.
- Every key has its own direction: `ORDER BY team, score DESC` sorts team upwards and score downwards, and `ORDER BY team DESC, score, name` mixes the two the other way round.
- A `NULL` sorts last in both directions. `NULLS FIRST` on a key moves the NULLs of that key to the front, as the second query does for score; `NULLS LAST` states the default.
- Rows that tie on every key come out in no promised order. Add a column that breaks the ties, as `name` is added in the second and third queries; every query here has keys that leave no ties.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I take the first or last N rows?](../65-take-first-last-n-rows/page.md) (rank 65)
- How do I get the top N rows per group? (rank 47)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
