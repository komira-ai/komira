# How do I detect outliers?

Flag the values far from the mean with a z-score: join every row to one row of statistics and keep the rows more than a chosen number of standard deviations away. Or flag the values outside the quartile fences with the interquartile-range rule, whose quartiles come from `quantile_cont`.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows: ten order
-- totals, two of them far from the rest.
COPY (
  SELECT 1 AS id, 10 AS total
  UNION ALL SELECT 2, 12
  UNION ALL SELECT 3, 11
  UNION ALL SELECT 4, 13
  UNION ALL SELECT 5, 12
  UNION ALL SELECT 6, 11
  UNION ALL SELECT 7, 10
  UNION ALL SELECT 8, 95
  UNION ALL SELECT 9, 12
  UNION ALL SELECT 10, -40
) TO 'orders.csv' (FORMAT csv, HEADER true);

-- A z-score rule: flag a value more than 1.5 standard deviations from the
-- mean. stddev_pop is the population standard deviation. The z-score is a
-- DOUBLE: it is kept in hundredths, as an integer, and written as text with
-- two decimals.
WITH stats AS (
  SELECT avg(total) AS mean, stddev_pop(total) AS sd
  FROM read_csv('orders.csv')
),
flagged AS (
  SELECT id, total, CAST(round((total - mean) / sd * 100) AS BIGINT) AS h
  FROM read_csv('orders.csv'), stats
  WHERE abs(total - mean) > 1.5 * sd
)
SELECT id, total,
  concat(CASE WHEN h < 0 THEN '-' ELSE '' END,
    CAST(abs(h) // 100 AS VARCHAR), '.',
    CASE WHEN abs(h) % 100 < 10 THEN '0' ELSE '' END,
    CAST(abs(h) % 100 AS VARCHAR)) AS z
FROM flagged
ORDER BY id;

-- The same rule with a cut-off of 3: no value is that far, so the result
-- has its column names and no row.
WITH stats AS (
  SELECT avg(total) AS mean, stddev_pop(total) AS sd
  FROM read_csv('orders.csv')
)
SELECT id, total
FROM read_csv('orders.csv'), stats
WHERE abs(total - mean) > 3 * sd
ORDER BY id;

-- The quartiles, from quantile_cont, in whole hundredths: Q1 is 10.25 and
-- Q3 is 12.
SELECT CAST(q1 * 100 AS BIGINT) AS q1_x100, CAST(q3 * 100 AS BIGINT) AS q3_x100
FROM (
  SELECT quantile_cont(total, 0.25) AS q1, quantile_cont(total, 0.75) AS q3
  FROM read_csv('orders.csv')
);

-- The interquartile-range rule: flag a value below Q1 - 1.5 * IQR or above
-- Q3 + 1.5 * IQR, where the IQR is Q3 - Q1.
WITH quartiles AS (
  SELECT quantile_cont(total, 0.25) AS q1, quantile_cont(total, 0.75) AS q3
  FROM read_csv('orders.csv')
)
SELECT id, total
FROM read_csv('orders.csv'), quartiles
WHERE total < q1 - 1.5 * (q3 - q1) OR total > q3 + 1.5 * (q3 - q1)
ORDER BY id;
```

Output:

<!-- include expected_output.txt -->
```text
Count
10
id	total	z
8	95	2.60
10	-40	-1.77
id	total
q1_x100	q3_x100
1025	1200
id	total
8	95
10	-40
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

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (10).
- The `stats` query is one row, the mean and the standard deviation, and `FROM read_csv('orders.csv'), stats` puts it beside every row. The first query keeps the rows more than 1.5 standard deviations from the mean; the sample is small, so the cut-off is 1.5, where a common choice on larger data is 3. The second query uses 3 and finds no row, so it prints its column names alone.
- `stddev_pop` is the population standard deviation, as in the Python example; `stddev_samp` (also `stddev`) is the sample one.
- The interquartile-range rule flags a value below Q1 - 1.5 * IQR or above Q3 + 1.5 * IQR. `quantile_cont(total, 0.25)` and `quantile_cont(total, 0.75)` are the quartiles by linear interpolation, as pandas' `quantile` gives them; a `quartiles` query of one row puts them beside every row, as `stats` does the mean. The third query prints them in whole hundredths: Q1 is 10.25 and Q3 is 12, so the fences are 7.625 and 14.625.
- A z-score is a `DOUBLE`, which Python and JavaScript do not always write alike (Python writes `7.0` where JavaScript writes `7`), and `CAST(<float> AS VARCHAR)` and `round(x, 2)` are refused by name today. So the first query rounds the z-score in hundredths to a whole number, casts it to `BIGINT`, and writes it as text with `concat`: the sign, the whole part, a point and two digits, with a `0` before a single digit. The Python lines and the TypeScript lines then print the same bytes.
- The mean is itself pulled by the outliers, so a large outlier can hide a smaller one; the quartiles are not, so the interquartile-range rule is the steadier of the two. Either is a first look, not a verdict.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
