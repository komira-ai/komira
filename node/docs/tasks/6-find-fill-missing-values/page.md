# How do I find and fill missing values?

Find missing values with `IS NULL` and `count(*) - count(column)`, and fill them with `COALESCE(column, value)`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A small CSV file: an empty field reads as NULL.
writeFileSync("readings.csv", "id,city,score,qty\n1,Oslo,12.5,3\n2,,8.0,\n3,Lima,,\n4,Rome,,\n");

// Prints a result: a line of its column names, then a line per row, the
// values separated by a tab.
async function print(result: Result): Promise<void> {
  const table = await result.toArrow();
  const names = table.schema.fields.map((f) => f.name);
  console.log(names.join("\t"));
  for (const row of table) {
    console.log(names.map((n) => { const v: unknown = row[n]; return v == null ? "NULL" : String(v); }).join("\t"));
  }
}

const s = new Session();

// IS NULL finds the rows with a missing value.
await print(await s.sql(
  "SELECT id FROM read_csv('readings.csv') WHERE score IS NULL ORDER BY id",
));

// count(*) less count(column) counts the missing values of each column.
await print(await s.sql(
  "SELECT count(*) - count(city) AS city_missing," +
    " count(*) - count(score) AS score_missing," +
    " count(*) - count(qty) AS qty_missing FROM read_csv('readings.csv')",
));

// COALESCE puts a value where one is missing.
await print(await s.sql(
  "SELECT id, COALESCE(city, 'unknown') AS city," +
    " COALESCE(score, 0) AS score, COALESCE(qty, 0) AS qty" +
    " FROM read_csv('readings.csv') ORDER BY id",
));

// A column that says whether a value is present.
await print(await s.sql(
  "SELECT id, CASE WHEN score IS NULL THEN 'no' ELSE 'yes' END AS has_score" +
    " FROM read_csv('readings.csv') ORDER BY id",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id
3
4
city_missing	score_missing	qty_missing
1	2	3
id	city	score	qty
1	Oslo	12.5	3
2	unknown	8	0
3	Lima	0	0
4	Rome	0	0
id	has_score
1	yes
2	yes
3	no
4	no
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('readings.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. An empty field of the file reads as NULL.
- `count(*)` counts the rows and `count(column)` the values that are not NULL, so their difference is the number of missing values: 1 for city, 2 for score and 3 for qty.
- `WHERE score IS NULL` keeps the rows whose score is missing. A comparison such as `score = NULL` is never true, so it finds nothing.
- `COALESCE(a, b)` gives `a` unless it is NULL, then `b`. An integer literal beside a float column is read as a float, so `COALESCE(score, 0)` is a float column.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A float column gives a `number`, and `String` writes 8.0 as `8` and 0.0 as `0`, where the Python example prints `8.0` and `0.0`; 12.5 prints as `12.5`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I replace specific values such as 'N/A' with null?](../55-replace-values-with-null/page.md) (rank 55)
- How do I change a column's data type? (rank 12)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
