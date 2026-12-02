# How do I reshape long data to wide?

Use `PIVOT (max(score) FOR quarter IN ('q1', 'q2', 'q3'))`: one column per listed value, one row per value of the other columns. A `CASE WHEN` per column does the same by hand. The `PIVOT` statement that finds the columns in the data is not served yet.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: one row per name
-- and quarter. Bo has no q2 and Cy no q3, and Cy has two q2 rows.
COPY (
  SELECT 'Ana' AS name, 'q1' AS quarter, 10 AS score
  UNION ALL SELECT 'Ana', 'q2', 20
  UNION ALL SELECT 'Ana', 'q3', 30
  UNION ALL SELECT 'Bo', 'q1', 5
  UNION ALL SELECT 'Bo', 'q3', 7
  UNION ALL SELECT 'Cy', 'q1', 1
  UNION ALL SELECT 'Cy', 'q2', 2
  UNION ALL SELECT 'Cy', 'q2', 4
) TO 'scores.csv' (FORMAT csv, HEADER true);

-- PIVOT: one column per listed quarter, one row per name. A name with no row
-- for a quarter gets NULL; max keeps the larger of Cy's two q2 scores.
SELECT *
FROM read_csv('scores.csv') PIVOT (max(score) FOR quarter IN ('q1', 'q2', 'q3'))
ORDER BY name;

-- sum adds Cy's two q2 scores. q4, listed but in no row, is a column of NULLs.
SELECT *
FROM read_csv('scores.csv') PIVOT (sum(score) FOR quarter IN ('q1', 'q2', 'q3', 'q4'))
ORDER BY name;

-- The same table by hand: one aggregate over CASE WHEN per new column,
-- grouped by the row key.
SELECT name,
  max(CASE WHEN quarter = 'q1' THEN score END) AS q1,
  max(CASE WHEN quarter = 'q2' THEN score END) AS q2,
  max(CASE WHEN quarter = 'q3' THEN score END) AS q3
FROM read_csv('scores.csv')
GROUP BY name
ORDER BY name;
```

Output:

<!-- include expected_output.txt -->
```text
Count
8
name	q1	q2	q3
Ana	10	20	30
Bo	5	NULL	7
Cy	1	4	NULL
name	q1	q2	q3	q4
Ana	10	20	30	NULL
Bo	5	NULL	7	NULL
Cy	1	6	NULL	NULL
name	q1	q2	q3
Ana	10	20	30
Bo	5	NULL	7
Cy	1	4	NULL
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'scores.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (8).
- `PIVOT` groups by every column it does not name: here `name`, since `quarter` is the `FOR` column and `score` is inside the aggregate. A name with no row for a quarter gets NULL (Bo has no `q2`, Cy has no `q3`).
- With more than one row per name and quarter, the aggregate decides what the cell holds: Cy's two `q2` scores give 4 with `max` and 6 with `sum`.
- The new columns are the values listed after `IN`, named by them. A value listed that is in no row still makes a column, of NULLs (`q4`).
- This form is partial: the `PIVOT` statement, `PIVOT read_csv('scores.csv') ON quarter USING max(score)`, whose new columns are the values found in the data, is refused by name today (komira-ai/komira#2606). `probe_pivot_statement.sql` beside this page tries it and must fail with the line in `probe_pivot_statement.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- `max()` of an integer column is a `BIGINT`, and `sum()` of one is a `DECIMAL(38, 0)`; the Python lines and the TypeScript lines print both as their digits.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
