# How do I compute summary statistics of a column?

Aggregate the column in one `SELECT`: `count`, `count(DISTINCT ...)`, `min`, `max`, `sum`, `avg`, `median`, `quantile_cont`, `stddev_samp` and `var_samp`.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows.
-- NULLIF(0, 0) is an integer NULL, which COPY writes as an empty cell:
-- the statistics skip it.
COPY (
  SELECT 'a' AS item, 10 AS price
  UNION ALL SELECT 'b', 20
  UNION ALL SELECT 'c', 20
  UNION ALL SELECT 'd', 30
  UNION ALL SELECT 'e', 51
  UNION ALL SELECT 'f', NULLIF(0, 0)
) TO 'prices.csv' (FORMAT csv, HEADER true);

-- One row of aggregates over the column.
SELECT count(*) AS rows, count(price) AS n, count(DISTINCT price) AS distinct_n,
  min(price) AS lo, max(price) AS hi, sum(price) AS total
FROM read_csv('prices.csv');

-- avg is a DOUBLE: an outer query turns it into whole hundredths.
SELECT n, CAST(mean * 100 AS BIGINT) AS mean_x100
FROM (
  SELECT count(price) AS n, avg(price) AS mean
  FROM read_csv('prices.csv')
);

-- The median and the quartiles, and the sample standard deviation and
-- variance, are DOUBLEs too, turned into whole hundredths the same way.
SELECT CAST(m * 100 AS BIGINT) AS median_x100,
  CAST(q1 * 100 AS BIGINT) AS q1_x100, CAST(q3 * 100 AS BIGINT) AS q3_x100,
  CAST(sd * 100 AS BIGINT) AS sd_x100, CAST(v * 100 AS BIGINT) AS var_x100
FROM (
  SELECT median(price) AS m, quantile_cont(price, 0.25) AS q1,
    quantile_cont(price, 0.75) AS q3, stddev_samp(price) AS sd,
    var_samp(price) AS v
  FROM read_csv('prices.csv')
);
```

Output:

<!-- include expected_output.txt -->
```text
Count
6
rows	n	distinct_n	lo	hi	total
6	5	4	10	51	131
n	mean_x100
5	2620
median_x100	q1_x100	q3_x100	sd_x100	var_x100
2000	2000	3000	1556	24220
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

- A missing value (an empty cell of the CSV file) is skipped by every statistic: `count(*)` counts the 6 rows, `count(price)` the 5 values.
- `median(x)` is `quantile_cont(x, 0.5)`: both interpolate between the two middle values, and `quantile_cont(x, q)` takes one constant `q` from 0 to 1. They run over integer and double columns and give a `DOUBLE`. `stddev` and `variance` are the sample ones, the same as `stddev_samp` and `var_samp`; `stddev_pop` and `var_pop` are the population ones. Over one value the sample ones are NULL and the population ones 0.
- `sum` of an integer column is a `DECIMAL(38, 0)` (DuckDB's is a 128-bit integer, which Arrow has no type for), and both runs print its digits.
- `avg` is a `DOUBLE`, and so are `median`, `quantile_cont`, `stddev_samp` and `var_samp`. The Python lines print a whole double as `26.0` and the TypeScript lines as `26`, and a cast around an aggregate (`CAST(avg(price) AS BIGINT)`) or from a `DOUBLE` to `VARCHAR` is refused today. So the example takes the statistics in an inner query and casts them in the outer one, to whole hundredths, which both runs print the same: 2620 is a mean of 26.20, and 1556 a standard deviation of 15.56. The cast rounds half to even.
- The query of a single row needs no `ORDER BY`.

## Related

- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I get the distinct values of a column?](../63-get-distinct-values-column/page.md) (rank 63)
