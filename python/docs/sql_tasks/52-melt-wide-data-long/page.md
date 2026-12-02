# How do I melt (unpivot) wide data to long?

Use `UNPIVOT (score FOR quarter IN (q1, q2, q3))`: one row per listed column, the column's name in `quarter` and its value in `score`. `UNPIVOT INCLUDE NULLS` also keeps the rows whose value is NULL.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: one row per
-- name, one column per quarter. Bo has no q2 score: NULLIF(0, 0) is an
-- integer NULL, which COPY writes as an empty field.
COPY (
  SELECT 'Ana' AS name, 10 AS q1, 20 AS q2, 30 AS q3
  UNION ALL SELECT 'Bo', 5, NULLIF(0, 0), 7
  UNION ALL SELECT 'Cy', 1, 2, 3
) TO 'scores.csv' (FORMAT csv, HEADER true);

-- UNPIVOT: one row per name and listed column. The column's name goes into
-- quarter and its value into score; a NULL score gives no row.
SELECT *
FROM read_csv('scores.csv') UNPIVOT (score FOR quarter IN (q1, q2, q3))
ORDER BY name, quarter;

-- INCLUDE NULLS keeps Bo's missing q2 as a row with a NULL score.
SELECT *
FROM read_csv('scores.csv') UNPIVOT INCLUDE NULLS (score FOR quarter IN (q1, q2, q3))
ORDER BY name, quarter;

-- AS gives a column's row its own label, and a column not listed (q3) stays
-- a column, repeated on each of its name's rows.
SELECT *
FROM read_csv('scores.csv') UNPIVOT (score FOR quarter IN (q1 AS 'first', q2 AS 'second'))
ORDER BY name, quarter;

-- The same rows by hand: one SELECT per column, stacked with UNION ALL, which
-- keeps the NULL score.
SELECT name, 'q1' AS quarter, q1 AS score FROM read_csv('scores.csv')
UNION ALL SELECT name, 'q2', q2 FROM read_csv('scores.csv')
UNION ALL SELECT name, 'q3', q3 FROM read_csv('scores.csv')
ORDER BY name, quarter;
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
name	quarter	score
Ana	q1	10
Ana	q2	20
Ana	q3	30
Bo	q1	5
Bo	q3	7
Cy	q1	1
Cy	q2	2
Cy	q3	3
name	quarter	score
Ana	q1	10
Ana	q2	20
Ana	q3	30
Bo	q1	5
Bo	q2	NULL
Bo	q3	7
Cy	q1	1
Cy	q2	2
Cy	q3	3
name	q3	quarter	score
Ana	30	first	10
Ana	30	second	20
Bo	7	first	5
Cy	3	first	1
Cy	3	second	2
name	quarter	score
Ana	q1	10
Ana	q2	20
Ana	q3	30
Bo	q1	5
Bo	q2	NULL
Bo	q3	7
Cy	q1	1
Cy	q2	2
Cy	q3	3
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'scores.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (3). Bo's `q2` is `NULLIF(0, 0)`, an integer NULL, which COPY writes as an empty field and `read_csv` reads back as NULL.
- `UNPIVOT` keeps every column it does not list (`name`, and `q3` in the third statement), then adds the name column (`quarter`, holding each listed column's name, or its `AS` label) and the value column (`score`).
- `UNPIVOT` leaves out a NULL value (Bo has no `q2` row), as DuckDB does. `UNPIVOT INCLUDE NULLS (...)` keeps it as a row with a NULL score, and so does the `UNION ALL` form.
- The listed columns must be of one type: `UNPIVOT` over columns of different types is refused by name, where DuckDB would cast them to a common type. Cast them to one type first.
- The `UNPIVOT` statement, `UNPIVOT t ON c1, c2 INTO NAME n VALUE v`, is refused by name; the `UNPIVOT` clause above does the same.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY`.
- The scores are `BIGINT`; the Python lines and the TypeScript lines print them as their digits.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
