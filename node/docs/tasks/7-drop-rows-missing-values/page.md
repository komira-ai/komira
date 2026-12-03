# How do I drop rows with missing values?

Keep the rows with `WHERE column IS NOT NULL`: join the tests with `AND` to drop a row missing any of the columns, or with `OR` to drop it only when all of them are missing.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A small CSV file: an empty field reads as NULL.
writeFileSync(
  "people.csv",
  "id,name,score,city\n1,Ana,9.5,Oslo\n2,Bo,,Lima\n3,,7.0,\n4,,,Rome\n5,,,\n",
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

// Keep the rows with no missing value: test every column with IS NOT NULL.
await print(await s.sql(
  "SELECT id, name, score, city FROM read_csv('people.csv')" +
    " WHERE name IS NOT NULL AND score IS NOT NULL AND city IS NOT NULL" +
    " ORDER BY id",
));

// Test one column only: the rows whose score is present.
await print(await s.sql(
  "SELECT id, name, score, city FROM read_csv('people.csv')" +
    " WHERE score IS NOT NULL ORDER BY id",
));

// OR keeps a row that has a value in at least one of the columns.
await print(await s.sql(
  "SELECT id FROM read_csv('people.csv')" +
    " WHERE name IS NOT NULL OR score IS NOT NULL ORDER BY id",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	name	score	city
1	Ana	9.5	Oslo
id	name	score	city
1	Ana	9.5	Oslo
3	NULL	7	NULL
id
1
2
3
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('people.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- An empty CSV field reads as NULL, which the print function writes as `NULL`. `IS NOT NULL` keeps a row whose value is present; `AND` of the tests drops a row missing any of the columns, and `OR` drops it only when every tested column is missing.
- A NaN in a float column is a value in SQL, not NULL, so `IS NOT NULL` keeps it.
- `String` writes a double without a trailing zero, so the score 7.0 prints as `7` where the Python example prints `7.0`; 9.5 prints as `9.5`.
- Rows come back in no promised order unless the query sorts them, so every query here ends in `ORDER BY id`.

## Related

- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- [How do I replace specific values such as 'N/A' with null?](../55-replace-values-with-null/page.md) (rank 55)
- How do I remove duplicate rows? (rank 13)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
