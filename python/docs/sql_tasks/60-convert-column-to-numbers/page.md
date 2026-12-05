# How do I convert a column to numbers, turning bad values into null?

Keep each value that matches a number's pattern (`regexp_full_match`) and an empty string for the rest, write the result to a file with `COPY`, and read that file back: `read_csv` reads the column as numbers, with NULL in the empty fields. SQL's `TRY_CAST`, which would do it in one query, is not served yet.

<!-- include example.sql -->
```sql
-- The input file, made by COPY over a query of literal rows. Every value is
-- text; count and level hold some that are not numbers, and sensor d has
-- empty fields.
COPY (
  SELECT 'a' AS sensor, '12' AS count, '12.5' AS level
  UNION ALL SELECT 'b', 'oops', 'n/a'
  UNION ALL SELECT 'c', '7', '7'
  UNION ALL SELECT 'd', '', ''
  UNION ALL SELECT 'e', '3', '3.25'
) TO 'readings.csv' (FORMAT csv, HEADER true);

-- The columns read back as text.
SELECT sensor, count, level
FROM read_csv('readings.csv')
ORDER BY sensor;

-- Keep a value only where it reads as a number, an empty field where it
-- does not, and write the result to a new file.
COPY (
  SELECT sensor,
    CASE WHEN regexp_full_match(count, '[+-]?[0-9]+') THEN count ELSE '' END AS count,
    CASE WHEN regexp_full_match(level, '[+-]?[0-9]+(\.[0-9]+)?') THEN level ELSE '' END AS level
  FROM read_csv('readings.csv')
) TO 'numbers.csv' (FORMAT csv, HEADER true);

-- The new file reads count as integers and level as doubles, NULL in the
-- empty fields. level is shown in hundredths, an integer, because a double
-- prints differently from Python and from TypeScript.
SELECT sensor, count, CAST(round(level * 100) AS BIGINT) AS level_x100
FROM read_csv('numbers.csv')
ORDER BY sensor;

-- The converted columns are numbers, so they aggregate: NULLs are skipped.
SELECT count_sum, CAST(round(level_mean * 100) AS BIGINT) AS level_mean_x100
FROM (
  SELECT sum(count) AS count_sum, avg(level) AS level_mean
  FROM read_csv('numbers.csv')
) AS totals;
```

Output:

<!-- include expected_output.txt -->
```text
Count
5
sensor	count	level
a	12	12.5
b	oops	n/a
c	7	7
d	NULL	NULL
e	3	3.25
Count
5
sensor	count	level_x100
a	12	1250
b	NULL	NULL
c	7	700
d	NULL	NULL
e	3	325
count_sum	level_mean_x100
22	758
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

- This form is partial: it converts plain integer and decimal spellings, through a file, and leaves the one-query conversion and DuckDB's other number spellings (such as `1e3`) undone. SQL `TRY_CAST`, which turns text that is not a number into NULL, is refused by name today, and so is `CAST` from text to a number (komira-ai/komira#2402). `probe_try_cast.sql` beside this page tries `TRY_CAST` and must fail with the line in `probe_try_cast.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- So the example converts through a file: the `CASE` keeps the text of a value that matches the pattern and writes an empty string for the rest, and `read_csv` infers the new file's `count` as `BIGINT` and its `level` as `DOUBLE`, an empty field as NULL. The `CASE` needs its `ELSE ''`: a `CASE` over text with no `ELSE` (a NULL `ELSE`) is refused by name today, and so is `NULLIF` over text.
- The patterns take an optional sign, digits and, for `level`, an optional point with digits. Widen them if your data spells numbers another way, such as `1e3` or ` 7` with a space.
- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'readings.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5). Because `oops` and `n/a` are not numbers, `read_csv` reads `count` and `level` as text, and sensor d's empty fields as NULL.
- `sum` and `avg` skip the NULLs: the count sum is 22 and the mean of 12.5, 7 and 3.25 is 7.58.
- A `DOUBLE` value prints as `7.0` from the Python lines and `7` from the TypeScript lines, so the example prints `level` and the mean in hundredths, `CAST(round(x * 100) AS BIGINT)`. The mean is rounded in an outer query: a cast around an aggregate (`CAST(round(avg(level) * 100) AS BIGINT)`) is refused by name today.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- How do I replace specific values such as 'N/A' with null? (rank 55)
- How do I validate data: nulls, uniqueness, ranges? (rank 59)
