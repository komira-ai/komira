# How do I convert a folder of CSV files to Parquet?

Loop over the folder and run `COPY (SELECT * FROM read_csv('<file>')) TO '<file>.parquet' (FORMAT parquet)` through `s.sql` for each CSV file; each `COPY` writes one Parquet file and answers how many rows it wrote.

<!-- include example.ts -->
```typescript
import { mkdirSync, readdirSync, writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A folder of CSV files with the same columns.
mkdirSync("sales");
writeFileSync("sales/jan.csv", "order_id,item,qty\n1,apple,3\n2,pear,5\n");
writeFileSync("sales/feb.csv", "order_id,item,qty\n3,apple,2\n4,fig,7\n5,pear,1\n");
writeFileSync("sales/mar.csv", "order_id,item,qty\n6,fig,4\n");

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

// One Parquet file per CSV file: COPY writes the rows read_csv reads, and
// answers how many it wrote.
mkdirSync("parquet");
for (const name of readdirSync("sales").filter((n) => n.endsWith(".csv")).sort()) {
  const dest = name.replace(/\.csv$/, ".parquet");
  const copied = await (await s.sql(
    `COPY (SELECT * FROM read_csv('sales/${name}')) TO 'parquet/${dest}' (FORMAT parquet)`,
  )).toArrow();
  const count: unknown = copied.getChild("Count")?.get(0);
  console.log(`${name} -> ${dest} ${String(count)} rows`);
}

// Read one of the new files back.
await s.registerParquet("feb", "parquet/feb.parquet");
await print(await s.sql("SELECT * FROM feb ORDER BY order_id"));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
feb.csv -> feb.parquet 3 rows
jan.csv -> jan.parquet 2 rows
mar.csv -> mar.parquet 1 rows
order_id	item	qty
3	apple	2
4	fig	7
5	pear	1
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The column names and types come from the CSV file (`read_csv` infers them from the start of the file), and the Parquet file keeps them. The file is read in the query, where the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- Each CSV file becomes its own Parquet file. `read_csv` takes one file path, so the loop names each file. `COPY ... TO` takes `COMPRESSION` (for example `zstd` or `snappy`) beside `FORMAT parquet`.
- The answer of a `COPY` is one row, `Count`; `getChild("Count")?.get(0)` reads it as a `bigint`, which a template string writes without the `n`.
- The loop sorts the names `readdirSync` gives, so the files are converted in a fixed order; a directory listing has no promised order.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
