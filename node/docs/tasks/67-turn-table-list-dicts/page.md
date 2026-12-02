# How do I turn a table into a list of dicts?

Read the answer with `toArrow()`, then `table.toArray().map((row) => row.toJSON())` gives an array of plain objects, one per row, keyed by column name.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("people.csv", "id,name,city\n1,Ana,Oslo\n2,Bo,Lima\n3,Cy,Oslo\n");

// JSON.stringify refuses a bigint, which is how a row gives a 64-bit integer:
// this writes it as a number.
function json(value: unknown): string {
  return JSON.stringify(value, (_key, v: unknown) => (typeof v === "bigint" ? Number(v) : v));
}

const s = new Session();

// The answer is read into an apache-arrow Table; toArray() gives its rows, and
// toJSON() makes each row a plain object keyed by column name.
const table = await (await s.sql("SELECT id, name FROM read_csv('people.csv') ORDER BY id")).toArrow();
const rows = table.toArray().map((row) => row.toJSON());
console.log(json(rows));
console.log(rows.length, typeof rows[0].id, typeof rows[0].name);

// The other shape: one array per column.
const columns = Object.fromEntries(table.schema.fields.map((f) => [f.name, [...(table.getChild(f.name) ?? [])]]));
console.log(json(columns));

// Every column of the file, in its order.
const all = await (await s.sql("SELECT * FROM read_csv('people.csv') ORDER BY id")).toArrow();
console.log(json(all.toArray().map((row) => row.toJSON())));

// An answer with no row is an empty array.
const none = await (await s.sql("SELECT id, name FROM read_csv('people.csv') WHERE id > 10")).toArrow();
console.log(json(none.toArray().map((row) => row.toJSON())));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
[{"id":1,"name":"Ana"},{"id":2,"name":"Bo"},{"id":3,"name":"Cy"}]
3 bigint string
{"id":[1,2,3],"name":["Ana","Bo","Cy"]}
[{"id":1,"name":"Ana","city":"Oslo"},{"id":2,"name":"Bo","city":"Lima"},{"id":3,"name":"Cy","city":"Oslo"}]
[]
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('people.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also gets the rows from the pandas-shaped and polars-shaped frames; the TypeScript package has no frame API, so the example reads them from SQL.
- `toArray()` gives the rows as `apache-arrow` row objects, which read a column by name (`row["id"]`) but are views over the `Table`; `toJSON()` copies a row into a plain object, which outlives the `Table` and goes anywhere an object does. Each object has the columns of the answer, in their order.
- An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`, and `JSON.stringify` refuses a `bigint`: the example's `json` writes it as a number, which is exact up to `Number.MAX_SAFE_INTEGER` (2^53 - 1). To keep larger values exact, write them as strings instead, or cast them in the query (`CAST(id AS VARCHAR)`).
- The other shape, one array per column, is each column's `Vector` spread into an array: `[...table.getChild(name)]`.
- An answer with no row is an empty array. A `Result` is read once: `toArrow()` reads it, so keep the `Table` if you need both shapes.
- `toArray()` builds every row in memory; for a large answer, filter or `LIMIT` first, or read the record batches with `for await`.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY id`.

## Related

- [How do I turn a query result into pandas, polars or Arrow?](../33-turn-query-result-pandas-polars-arrow/page.md) (rank 33)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- [How do I take the first or last N rows?](../65-take-first-last-n-rows/page.md) (rank 65)
- [How do I reorder columns?](../66-reorder-columns/page.md) (rank 66)
- [How do I loop over the rows of a table?](../68-loop-over-rows-table/page.md) (rank 68)
