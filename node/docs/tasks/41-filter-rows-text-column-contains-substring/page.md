# How do I filter rows where a text column contains a substring?

Filter in the SQL text with `LIKE '%text%'` (`ILIKE` to ignore case), or with `contains(column, 'text')`, which takes the text literally.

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
  "products.csv",
  "id,name\n1,Red Widget\n2,blue widget\n3,Gadget (large)\n4,Widget Pro\n5,Gizmo\n",
);

// LIKE matches a pattern, where % is any text; it is case-sensitive.
await print(await s.sql("SELECT id, name FROM read_csv('products.csv') WHERE name LIKE '%Widget%' ORDER BY id"));

// contains() matches the text itself, so ( needs no escaping.
await print(await s.sql("SELECT id, name FROM read_csv('products.csv') WHERE contains(name, '(large)') ORDER BY id"));

// Case-insensitive: ILIKE.
await print(await s.sql("SELECT id, name FROM read_csv('products.csv') WHERE name ILIKE '%widget%' ORDER BY id"));

// starts_with() matches the start of the text.
await print(await s.sql("SELECT id, name FROM read_csv('products.csv') WHERE starts_with(name, 'Widget') ORDER BY id"));

// NOT LIKE keeps the rows that do not match.
await print(await s.sql("SELECT id, name FROM read_csv('products.csv') WHERE name NOT LIKE '%Widget%' ORDER BY id"));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	name
1	Red Widget
4	Widget Pro
id	name
3	Gadget (large)
id	name
1	Red Widget
2	blue widget
4	Widget Pro
id	name
4	Widget Pro
id	name
2	blue widget
3	Gadget (large)
5	Gizmo
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('products.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- In `LIKE`, `%` matches any run of text and `_` one character; `contains(name, 'text')` and `starts_with(name, 'text')` take the text literally, so `(` and `.` need no escaping.
- `LIKE` is case-sensitive, so `'%Widget%'` misses `blue widget`; `ILIKE` matches it.
- `LIKE` reads `%` and `_` in its pattern as wildcards, so to find a text that holds them, use `contains()`, which takes it literally.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29)
- [How do I extract part of a string with a regex?](../40-extract-part-string-regex/page.md) (rank 40)
- How do I lowercase, trim and replace text in a column? (rank 42)
