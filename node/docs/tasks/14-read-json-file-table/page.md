# How do I read a JSON file into a table?

Write or receive a JSON Lines file (one object per line) and read it as a table with `read_json('file.jsonl')` in the query.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A JSON Lines file: one flat object per line. A key a record lacks reads as NULL.
writeFileSync(
  "people.jsonl",
  '{"id": 1, "name": "ana", "score": 9}\n{"id": 2, "name": "bo", "score": 7}\n{"id": 3, "name": "cy"}\n',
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

// read_json reads the file as a table in the query itself: the column names
// and types come from the file.
await print(await s.sql("SELECT id, name, score FROM read_json('people.jsonl') ORDER BY id"));

// A table from a file is queried like any other.
await print(await s.sql(
  "SELECT count(*) AS n, count(score) AS scored, max(score) AS best FROM read_json('people.jsonl')",
));

// A bare file name in FROM reads the same file.
await print(await s.sql("SELECT name FROM 'people.jsonl' WHERE score IS NULL"));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	name	score
1	ana	9
2	bo	7
3	cy	NULL
n	scored	best
3	2	9
name
cy
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The JSON Lines file is read in the query, with `read_json('people.jsonl')`, where the Python example registers it with `register_json`. The engine infers column names and types from the start of the file; the rows are read when a query runs. A key a record lacks reads as NULL: `count(score)` counts the 2 values that are not NULL among the 3 rows. A bare `FROM 'people.jsonl'` reads the same file, and `read_json_auto` and `read_ndjson` are other spellings of the table function.
- The package's `registerCsv` and `registerNdjson` reject with `UnsupportedOperation` today, so the file is read by name in the SQL text.
- A file that is one JSON array of records (`[{...}, {...}]`) is read too: `read_json('file', format='auto')` (the default) reads a file whose first non-blank character is `[` as an array and any other as JSON Lines; `format='array'` on a JSON Lines file and `format='newline_delimited'` on an array file are refused.
- A record's nested object is a STRUCT column whose fields are the keys seen in any record, in the order first seen. Select a field with `s.field`, or every field with `unnest(s)`.
- Not read, and refused by name: a list (an array value) inside a record, an object nested inside a nested object (only one level is read), an object in one record and a plain value in another, a column whose only objects are empty, and an array whose elements are not objects (an array of arrays). Lists and deeper nesting are tracked by komira-ai/komira#2515.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- How do I flatten nested JSON into columns? (rank 45)
- How do I read a JSON file and write the records to a database? (rank 22)
