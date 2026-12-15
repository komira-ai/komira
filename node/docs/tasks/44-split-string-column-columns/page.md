# How do I split a string column into several columns?

Take each part with its own `regexp_extract`, one capture group of the same pattern per column, in the SQL text you pass to `s.sql(...)`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Cy has one name only.
writeFileSync("people.csv", "id,full_name\n1,Ana Smith\n2,Bo Lee\n3,Cy\n");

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

// One regexp_extract per part, each taking one capture group of the same
// pattern, beside the name they come from. A part the string lacks is '',
// printed as nothing.
await print(await s.sql(
  "SELECT id," +
    " regexp_extract(full_name, '^(\\S+) ?(.*)$', 1) AS first," +
    " regexp_extract(full_name, '^(\\S+) ?(.*)$', 2) AS last, full_name" +
    " FROM read_csv('people.csv') ORDER BY id",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	first	last	full_name
1	Ana	Smith	Ana Smith
2	Bo	Lee	Bo Lee
3	Cy		Cy
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- This form is partial: it splits with a pattern, not on a separator. `split_part(s, ' ', 2)`, which DuckDB defines over a list subscript (`string_split(s, ' ')[2]`), is refused by name today (`probe_split_part.ts` holds the refusal), and so is the subscript itself: the engine has no expression that indexes a list yet (komira-ai/komira#2375). `string_split` alone works, and gives the pieces as one list per row.
- The CSV file is read in the query, with `read_csv('people.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The pattern is written `\\S` in the TypeScript string, which puts `\S` in the SQL text.
- The pandas-shaped `.str.extract()` of the Python example has no counterpart in this package, so the example shows only the SQL.
- `regexp_extract(s, pattern, group)` gives the text that capture group `group` matched, and `''` when the pattern does not match or the group matched nothing. In `^(\S+) ?(.*)$` group 1 is the first run of non-space characters and group 2 is everything after the space that follows it, so a name of three words puts the last two in `last`.
- Cy has one name only, so its `last` is the empty string, printed as nothing between two tabs.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- How do I filter rows where a text column contains a substring? (rank 41)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)
- [How do I concatenate string columns?](../43-concatenate-string-columns/page.md) (rank 43)
