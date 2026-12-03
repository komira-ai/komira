# How do I read a CSV file?

Read it in the query with `read_csv('<file>')`: `await s.sql("SELECT * FROM read_csv('people.csv')")` takes the column names from the header line and the types from the rows.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A small CSV file to read: an empty field reads as NULL.
writeFileSync("people.csv", "id,name,city,score\n1,Ana,Oslo,9.5\n2,Bo,Lima,7.0\n3,Cy,Oslo,\n");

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

// read_csv reads the file in the query: the column names come from the
// header line and the types from the rows.
await print(await s.sql("SELECT * FROM read_csv('people.csv') ORDER BY id"));

// The Arrow type of each column.
const people = await (await s.sql("SELECT * FROM read_csv('people.csv')")).toArrow();
console.log(people.schema.fields.map((f) => `${f.name} ${String(f.type)}`).join("\t"));

// Another delimiter: one ASCII character between fields, named by delim.
writeFileSync("people.tsv", "id\tname\n1\tAna\n2\tBo\n");
await print(await s.sql("SELECT * FROM read_csv('people.tsv', delim = '\t') ORDER BY id"));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	name	city	score
1	Ana	Oslo	9.5
2	Bo	Lima	7
3	Cy	Oslo	NULL
id Int64	name Utf8	city Utf8	score Float64
id	name
1	Ana
2	Bo
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('<file>')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- An empty field reads as NULL: `apache-arrow` gives it as `null`, printed `NULL`.
- `toArrow()` gives an `apache-arrow` `Table`, whose `schema` names each column's Arrow type. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`, and `String` writes it without the `n`. A float column is a `number`, and `String` writes `7.0` as `7`, where Python writes `7.0`.
- `read_csv` takes options after the file name, each written `name = value`: `delim` is one character (`sep` and `delimiter` are the same option), and `header = false` reads a file with no header line, its columns named `column0`, `column1`, ... as DuckDB names them. In the TypeScript string, `'\t'` is a tab, so the SQL text holds the tab itself.
- Rows come back in no promised order unless the query sorts them, so each query that prints rows ends in `ORDER BY`.

## Related

- How do I read a Parquet file? (rank 15)
- How do I read many files matching a pattern into one table? (rank 19)
- [How do I read a CSV with an odd delimiter, no header or extra lines?](../100-read-csv-odd-delimiter-no-header/page.md) (rank 100)
- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
