# How do I write a table to a CSV file?

Run `COPY (query) TO 'out.csv' (FORMAT csv, HEADER true)`: it writes the query's rows to the file and answers how many it wrote.

<!-- include example.ts -->
```typescript
import { readFileSync, writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A small CSV file: an empty cell reads as NULL.
writeFileSync("sales.csv", "id,region,qty,amount\n1,north,2,25\n2,south,5,\n3,north,3,45\n4,east,1,10\n");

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

// COPY writes a query's rows to a CSV file and answers how many it wrote.
await print(await s.sql(
  "COPY (SELECT id, region, amount FROM read_csv('sales.csv')" +
    " WHERE region <> 'east' ORDER BY id)" +
    " TO 'out.csv' (FORMAT csv, HEADER true)",
));
process.stdout.write(readFileSync("out.csv", "utf8"));

// Any query can be written: here the totals of each region.
await print(await s.sql(
  "COPY (SELECT region, sum(qty) AS qty FROM read_csv('sales.csv')" +
    " GROUP BY region ORDER BY region)" +
    " TO 'totals.csv' (FORMAT csv, HEADER true)",
));
process.stdout.write(readFileSync("totals.csv", "utf8"));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
Count
3
id,region,amount
1,north,25
2,south,
3,north,45
Count
3
region,qty
east,1
north,5
south,5
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. An empty cell of the file reads as NULL.
- `COPY (query) TO 'file' (FORMAT csv, HEADER true)` runs through `s.sql` like any statement and answers one row, `Count`, the rows written, which `print` shows. The file is then read with `readFileSync`: a header row, `,` between cells, an integer NULL as an empty cell, and a string quoted only when it needs it. The write replaces an existing file.
- The destination is a local path. A path ending in `.csv` needs no `FORMAT`; a name with no known extension is refused by name (`COPY_FORMAT_NOT_INFERRED`). A `.gz` or `.zst` name, or `COMPRESSION gzip` or `zstd`, writes a compressed file.
- The CSV options of `COPY` are DuckDB's: `DELIMITER` (also `DELIM` and `SEP`), `QUOTE`, `ESCAPE`, `NULL` (also `NULLSTR`), `HEADER true` or `false` (bare `HEADER` is true), `DATEFORMAT` and `TIMESTAMPFORMAT`, beside `FORMAT`, `COMPRESSION`, `COMPRESSION_LEVEL`, `ARRAY` and `PARTITION_BY`. `(FORMAT csv, DELIMITER '|', HEADER false, NULL 'NA')` writes the bytes DuckDB writes for the same options; a value DuckDB refuses, or one this engine does not write (a delimiter of more than one byte), is refused by name.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A `Count` is a 64-bit integer too.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- How do I turn a query result into pandas, polars or Arrow? (rank 33)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)
