# How do I write a dataset partitioned by a column?

Add `PARTITION_BY (<columns>)` to a `COPY` run through `s.sql`: it writes one `column=value` directory per distinct value, one file in each, and answers how many rows it wrote.

<!-- include example.ts -->
```typescript
import { readdirSync, writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync("sales.csv", "order_id,amount,year,month\n1,120,2027,1\n2,40,2027,2\n3,75,2028,1\n4,200,2027,1\n");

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

// PARTITION_BY writes one directory per (year, month) pair, with one file in
// each, and answers how many rows it wrote.
await print(await s.sql(
  "COPY (SELECT order_id, amount, year, month FROM read_csv('sales.csv') ORDER BY order_id)" +
    " TO 'sales_by_month' (FORMAT parquet, PARTITION_BY (year, month))",
));

// The files, named relative to the directory.
const files = readdirSync("sales_by_month", { encoding: "utf8", recursive: true })
  .filter((name) => name.endsWith(".parquet"))
  .sort();
for (const name of files) {
  console.log(name);
}

// Read the tree back: the year and month directories become columns again.
await s.registerParquet("back", "sales_by_month/**/*.parquet");
await print(await s.sql("SELECT order_id, amount, year, month FROM back ORDER BY order_id"));

// A WHERE on a partition column reads only the matching directory.
await print(await s.sql("SELECT order_id FROM back WHERE year = 2027 AND month = 1 ORDER BY order_id"));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
Count
4
year=2027/month=1/data_0.parquet
year=2027/month=2/data_0.parquet
year=2028/month=1/data_0.parquet
order_id	amount	year	month
1	120	2027	1
2	40	2027	2
3	75	2028	1
4	200	2027	1
order_id
1
4
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The tree is the one DuckDB's `COPY ... PARTITION_BY` writes: one directory level per listed column, in the list's order, `column=value`, and one file per directory named `data_0.parquet`. `PARTITION_BY year` without parentheses names one column.
- The partition columns are not stored in the files; a reader takes them from the directory names, with Hive partitioning (`read_parquet('<dir>/**/*.parquet', hive_partitioning = true)`).
- The target must not exist or be an empty directory, and its parent directory must exist. A target that is a file or holds anything is refused with `COPY_TARGET_EXISTS`, and `OVERWRITE`, `OVERWRITE_OR_IGNORE`, `APPEND`, `WRITE_PARTITION_COLUMNS`, `FILE_SIZE_BYTES`, `PER_THREAD_OUTPUT` and `FILENAME_PATTERN` are refused by name.
- A partition column may be an integer, a boolean, a string, a date or a decimal. A float, timestamp or other column is refused with `COPY_TYPE_UNSUPPORTED` before anything is written.
- `s.registerParquet(name, glob)` names the tree as one table, as the Python example's `register_parquet` does; the year and month directories become columns again.
- `readdirSync` with `recursive: true` lists the files; the example sorts the names, because a directory listing has no promised order.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- [How do I read a partitioned dataset and skip partitions you do not need?](../98-read-partitioned-dataset-skip-partitions-need/page.md) (rank 98)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
