# How do I extract part of a string with a regex?

`regexp_extract(text, pattern, group)` in the SQL text returns the text of one capture group of a regular expression.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

writeFileSync(
  "contacts.csv",
  "id,contact\n1,ana@shop.example\n2,bo@mail.example\n3,no email\n4,cy@shop.example\n",
);

// regexp_extract(text, pattern, group) returns the text of one capture group,
// and an empty string where the pattern does not match (row 3).
await print(await s.sql(
  "SELECT id," +
    " regexp_extract(contact, '^([a-z]+)@', 1) AS name," +
    " regexp_extract(contact, '@([a-z.]+)', 1) AS domain," +
    " contact" +
    " FROM read_csv('contacts.csv') ORDER BY id",
));

// Group 0 is the whole match. regexp_matches keeps the rows that match.
await print(await s.sql(
  "SELECT id, regexp_extract(contact, '[a-z]+@shop', 0) AS matched" +
    " FROM read_csv('contacts.csv') WHERE regexp_matches(contact, '@shop[.]') ORDER BY id",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	name	domain	contact
1	ana	shop.example	ana@shop.example
2	bo	mail.example	bo@mail.example
3			no email
4	cy	shop.example	cy@shop.example
id	matched
1	ana@shop
4	cy@shop
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('contacts.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- A string the pattern does not match gives an empty string `''`, as in DuckDB, where pandas gives `NaN`: row 3 shows it in `name` and `domain`. `nullif(..., '')`, which would turn it into `NULL`, is refused today for a text column, so the example prints `contact` after the parts, where an empty value is easy to see.
- `group` is an integer literal: 1 is the first pair of parentheses, and 0 (or leaving it out) is the whole match. The pattern is a SQL string literal inside the TypeScript string, so a backslash in it needs no doubling in SQL but does in a TypeScript string; `[.]` matches a dot without one.
- `regexp_matches(text, pattern)` is true when the pattern matches anywhere in the text, so it keeps the matching rows in `WHERE`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
- How do I lowercase, trim and replace text in a column? (rank 42)
- How do I split a string column into several columns? (rank 44)
