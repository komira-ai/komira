# How do I find (not drop) duplicate rows?

Group by the columns that define a duplicate and keep the groups with `count(*) > 1`, or put a window count on every row and filter on it, in the SQL text; `row_number()` keeps only the extra copies.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Rows 7 and 8 have no email: an empty field reads as NULL.
writeFileSync(
  "people.csv",
  "id,name,email\n" +
    "1,Ana,ana@example.com\n" +
    "2,Bo,bo@example.com\n" +
    "3,Ana B,ana@example.com\n" +
    "4,Cy,cy@example.com\n" +
    "5,Bo,bo@example.com\n" +
    "6,Bo,bo@example.com\n" +
    "7,Di,\n" +
    "8,Ed,\n",
);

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

// Group by the columns that define a duplicate and keep the groups seen
// twice or more. The rows with no email form one group of their own.
await print(await s.sql(
  "SELECT email, count(*) AS n FROM read_csv('people.csv')" +
    " GROUP BY email HAVING count(*) > 1 ORDER BY email",
));

// The key is every column named: name and email together find only Bo.
await print(await s.sql(
  "SELECT name, email, count(*) AS n FROM read_csv('people.csv')" +
    " GROUP BY name, email HAVING count(*) > 1 ORDER BY name, email",
));

// A window count keeps every row of each duplicated group, whole. The
// WHERE leaves out the rows with no email.
await print(await s.sql(
  "SELECT id, name, email FROM" +
    " (SELECT id, name, email, count(*) OVER (PARTITION BY email) AS n" +
    " FROM read_csv('people.csv') WHERE email IS NOT NULL) AS counted" +
    " WHERE n > 1 ORDER BY id",
));

// Only the extra copies: number the rows of each group and keep the later
// ones, so the first row of a group is not reported.
await print(await s.sql(
  "SELECT id, name, email FROM" +
    " (SELECT id, name, email, row_number() OVER (PARTITION BY name, email ORDER BY id) AS rn" +
    " FROM read_csv('people.csv')) AS numbered" +
    " WHERE rn > 1 ORDER BY id",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
email	n
ana@example.com	2
bo@example.com	3
NULL	2
name	email	n
Bo	bo@example.com	3
id	name	email
1	Ana	ana@example.com
2	Bo	bo@example.com
3	Ana B	ana@example.com
5	Bo	bo@example.com
6	Bo	bo@example.com
id	name	email
5	Bo	bo@example.com
6	Bo	bo@example.com
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('people.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also uses the pandas-shaped `groupby(...).transform("count")` and the polars-shaped `pl.len().over(...)`; the TypeScript package has no frame API, so the example does it in SQL.
- The first query lists each duplicated key with how many rows share it. The third keeps every row of a duplicated group; the fourth numbers the rows of a group with `row_number()` and keeps only the later copies, so the first row of each group is not reported.
- Name the columns of the key in `GROUP BY` / `PARTITION BY`: `email` alone finds rows 1 and 3 as duplicates, while `name, email` together does not, as the second query shows.
- Rows 7 and 8 have no email: an empty cell of the file reads as NULL. `GROUP BY` puts every row whose key is NULL in one group, so the first query reports them as duplicates of each other (`NULL 2`, last, since `ORDER BY` puts NULL after the values). The third query leaves them out with `WHERE email IS NOT NULL`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV, and `count(*)`, is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
- [How do I standardize inconsistent category spellings?](../58-standardize-inconsistent-category-spellings/page.md) (rank 58)
