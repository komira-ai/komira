# How do I make a pivot table?

Use `PIVOT (sum(amount) FOR product IN ('pen', 'ink'))`: one column per listed value, one row per value of the other columns. A `CASE WHEN` per column does the same by hand. The `PIVOT` statement that finds the columns in the data is not served yet.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows. south sells
-- only caps, a product the pivots below do not list.
COPY (
  SELECT 'east' AS region, 'pen' AS product, 10 AS amount
  UNION ALL SELECT 'east', 'ink', 5
  UNION ALL SELECT 'west', 'pen', 7
  UNION ALL SELECT 'west', 'pen', 3
  UNION ALL SELECT 'north', 'ink', 9
  UNION ALL SELECT 'south', 'cap', 4
) TO 'sales.csv' (FORMAT csv, HEADER true);

-- PIVOT: one column per listed product, one output row per region. A pair
-- that never occurs is NULL.
SELECT *
FROM read_csv('sales.csv') PIVOT (sum(amount) FOR product IN ('pen', 'ink'))
ORDER BY region;

-- count instead of sum: a pair that never occurs counts 0.
SELECT *
FROM read_csv('sales.csv') PIVOT (count(amount) FOR product IN ('pen', 'ink'))
ORDER BY region;

-- The same table with one conditional sum per new column; ELSE 0 turns a
-- missing pair into 0.
SELECT region,
  sum(CASE WHEN product = 'pen' THEN amount ELSE 0 END) AS pen,
  sum(CASE WHEN product = 'ink' THEN amount ELSE 0 END) AS ink
FROM read_csv('sales.csv')
GROUP BY region
ORDER BY region;
```

Output:

<!-- include expected_output.txt -->
```text
Count
6
region	pen	ink
east	10	5
north	NULL	9
south	NULL	NULL
west	10	NULL
region	pen	ink
east	1	1
north	0	1
south	0	0
west	2	0
region	pen	ink
east	10	5
north	0	9
south	0	0
west	10	0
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (6).
- `PIVOT` groups by every column it does not name: here `region`, since `product` is the `FOR` column and `amount` is inside the aggregate. Select the columns you want in a derived table first (`FROM (SELECT ...) PIVOT (...)`) to group by fewer.
- The new columns are the values listed after `IN`, named by them. A product that is not listed adds no column, and its rows still form their group: `south`, which sells only caps, has a row of NULLs.
- A pair that never occurs is NULL with `sum` (`north` has no `pen`), 0 with `count`, and 0 with the `CASE WHEN ... ELSE 0` form.
- `PIVOT` takes one aggregate; one with more is refused by name. Pivot each aggregate on its own and join the results.
- This form is partial: the `PIVOT` statement, `PIVOT read_csv('sales.csv') ON product USING sum(amount)`, whose new columns are the values found in the data, is refused by name today (komira-ai/komira#2606). `probe_pivot_statement.sql` beside this page tries it and must fail with the line in `probe_pivot_statement.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- A `sum()` of an integer column is a `DECIMAL(38, 0)`, and `count()` is an integer; the Python lines and the TypeScript lines print both as their digits.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
