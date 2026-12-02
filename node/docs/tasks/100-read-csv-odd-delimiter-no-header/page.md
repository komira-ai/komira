# How do I read a CSV with an odd delimiter, no header or extra lines?

Name the delimiter in the query, `read_csv('<file>', delim = '|')`, read a file with no header line with `read_csv('<file>', header = false)`, and skip the lines above the header with `read_csv('<file>', skip = n)`.

<!-- include example.ts -->
```typescript
import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A pipe-separated file and a semicolon-separated one, each with a header line.
writeFileSync("orders.psv", "id|name|qty\n1|Ana|3\n2|Bo|5\n");
writeFileSync("orders_eu.csv", "id;name;qty\n3;Cy;7\n4;Di;2\n");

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

// Name the delimiter in the query: read_csv takes it as delim.
await print(await s.sql("SELECT * FROM read_csv('orders.psv', delim = '|') ORDER BY id"));
await print(await s.sql("SELECT * FROM read_csv('orders_eu.csv', delim = ';') ORDER BY id"));

// No header line: header = false reads every line as a row, and the columns
// are named column0, column1, ... as DuckDB names them.
writeFileSync("scores.csv", '1,Ana,3\n2,"Bo, Jr.",5\n');
await print(await s.sql("SELECT * FROM read_csv('scores.csv', header = false) ORDER BY column0"));

// Lines above the header: skip = 1 drops the note on the first line, and the
// next line holds the column names.
writeFileSync("notes.csv", "exported by the till\nid,name\n1,Ana\n2,Bo\n");
await print(await s.sql("SELECT * FROM read_csv('notes.csv', skip = 1) ORDER BY id"));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
id	name	qty
1	Ana	3
2	Bo	5
id	name	qty
3	Cy	7
4	Di	2
column0	column1	column2
1	Ana	3
2	Bo, Jr.	5
id	name
1	Ana
2	Bo
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv`, where the Python example registers them with `register_csv(..., delimiter="|")`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- A delimiter is one ASCII character: `|`, `;`, a tab, or any other single ASCII character.
- A file with no header line: `read_csv('<file>', header = false)` reads every line as a row, and names the columns `column0`, `column1`, ... as DuckDB does (with eleven or more columns the index is padded to the same width: `column00`, `column01`, ..., `column10`). A quoted cell keeps its delimiter (`"Bo, Jr."`).
- Lines above the header: `read_csv('<file>', skip = n)` skips the first `n` lines, as DuckDB's `skip` does, and the next line holds the column names (or the first record, with `header = false`). A skipped line ends at a line feed, a carriage return plus line feed, or a lone carriage return, and a quote in it does not open a field. A negative `skip` is refused, and a `skip` that leaves no line to read is refused with `CSV_SKIP_PAST_END`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I run SQL on a CSV or Parquet file (or a DataFrame)?](../37-run-sql-csv-parquet-file/page.md) (rank 37)
- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
