# How do I concatenate string columns?

Call `concat` on the columns and the text between them, or `concat_ws` with a separator, in the SQL text you pass to `s.sql(...)`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Bo has no middle initial: an empty field, read as NULL.
writeFileSync("people.csv", "id,first,middle,last\n1,Ana,Q,Diaz\n2,Bo,,Lee\n3,Cy,R,Ito\n");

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

// concat joins the values as they are.
await print(await s.sql(
  "SELECT id, concat(first, ' ', last) AS name FROM read_csv('people.csv') ORDER BY id",
));

// concat_ws puts a separator between the values and skips a missing one.
await print(await s.sql(
  "SELECT id, concat_ws(' ', first, middle, last) AS name FROM read_csv('people.csv') ORDER BY id",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	name
1	Ana Diaz
2	Bo Lee
3	Cy Ito
id	name
1	Ana Q Diaz
2	Bo Lee
3	Cy R Ito
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- This form is partial: the `||` operator, the spelling most SQL uses, is refused by name today (`probe_pipe_operator.ts` holds the refusal). DuckDB's `a || b` is NULL when either side is NULL, and the engine cannot yet return a NULL string to do the same (komira-ai/komira#2373). `concat` gives the same answer wherever no value is NULL.
- The CSV file is read in the query, with `read_csv('people.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- Bo's middle initial is an empty field in the CSV text, which `read_csv` reads as NULL.
- `concat` joins its arguments as they are and skips a NULL one. `concat_ws(sep, ...)` puts `sep` between the values and skips a NULL one together with its separator, so Bo's name has one space, not two.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- How do I filter rows where a text column contains a substring? (rank 41)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44)
