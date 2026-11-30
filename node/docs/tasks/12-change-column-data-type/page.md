# How do I change a column's data type?

Cast it: `CAST(col AS type)` or `col::type`, to `INTEGER`, `BIGINT`, `REAL`, `DOUBLE` or, from an integer, `VARCHAR`. Text goes to a number the same way, or with `TRY_CAST(col AS type)` to get NULL where the text is no number.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A small CSV file of whole numbers: tenths is a length in tenths of a metre.
writeFileSync("items.csv", "id,tenths,qty\n1,25,3\n2,35,4\n3,100,5\n");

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

// CAST(x AS type) and x::type change a column's type. An integer goes to
// text with VARCHAR and to another integer width with INTEGER or BIGINT.
await print(await s.sql(
  "SELECT CAST(id AS VARCHAR) AS id_text, qty::BIGINT AS qty_big," +
    " CAST(qty AS INTEGER) AS qty_int FROM read_csv('items.csv') ORDER BY id",
));

// A number goes through DOUBLE and back to BIGINT: the cast to BIGINT
// rounds a half to the even integer, so 2.5 gives 2 and 3.5 gives 4.
await print(await s.sql(
  "SELECT id, CAST(CAST(tenths AS DOUBLE) / 10 AS BIGINT) AS metres" +
    " FROM read_csv('items.csv') ORDER BY id",
));

// Text goes to a number with the same cast, read as DuckDB reads it: a
// fraction rounds half away from zero, so '2.5' gives 3. CAST fails the
// query on text that is no number, and TRY_CAST answers NULL there instead.
await print(await s.sql(
  "SELECT CAST('12' AS BIGINT) AS twelve, CAST('2.5' AS BIGINT) AS rounded," +
    " TRY_CAST('n/a' AS BIGINT) AS not_a_number",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id_text	qty_big	qty_int
1	3	3
2	4	4
3	5	5
id	metres
1	2
2	4
3	10
twelve	rounded	not_a_number
12	3	NULL
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- Text is read as a number as DuckDB reads it: a sign, spaces around the number, `_` between digits, an exponent, and a fraction, which a cast to an integer rounds half away from zero (`'2.5'` gives 3, `'-2.5'` gives -3). `CAST` fails the query on text that is no number or is past the type's range, naming the text; `TRY_CAST` answers NULL there.
- The CSV file is read in the query, with `read_csv('items.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `CAST(x AS type)` and `x::type` are the same cast. `INTEGER`, `BIGINT`, `REAL` and `DOUBLE` are served as targets, and `VARCHAR` from an integer or a string operand. `CAST(<float or decimal> AS VARCHAR)` is refused by name today.
- A cast from a float to an integer rounds half to even, as DuckDB does: 2.5 gives 2 and 3.5 gives 4. Check a float column before casting it down.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A `DOUBLE` column gives a `number`, which `String` writes as `3` where the Python example prints `3.0`, so the example casts back to `BIGINT` before it prints.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- How do I parse strings into dates? (rank 23)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- How do I select or drop columns? (rank 34)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17)
