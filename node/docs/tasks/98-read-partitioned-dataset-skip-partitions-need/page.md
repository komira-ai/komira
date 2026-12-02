# How do I read a partitioned dataset and skip partitions you do not need?

Register the dataset by a glob over its files with `s.registerParquet`, or name the glob in `read_parquet`: the `key=value` directories become columns, and a `WHERE` on one of them leaves the other directories unread.

<!-- include example.ts -->
```typescript
import { mkdirSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";

import { Session, type Result } from "@komira-ai/komira";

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

// A Hive-partitioned dataset: one directory per yr and region, each holding a
// Parquet file of that partition's rows, which COPY writes from a CSV file.
writeFileSync(
  "orders.csv",
  "order_id,amount,yr,region\n1,120,2028,east\n2,80,2028,east\n3,45,2028,west\n" +
    "4,200,2029,east\n5,150,2029,east\n6,60,2029,west\n",
);
for (const [yr, region] of [[2028, "east"], [2028, "west"], [2029, "east"], [2029, "west"]]) {
  const folder = `sales/yr=${yr}/region=${region}`;
  mkdirSync(folder, { recursive: true });
  await (await s.sql(
    `COPY (SELECT order_id, amount FROM read_csv('orders.csv') WHERE yr = ${yr} AND region = '${region}')` +
      ` TO '${folder}/part-0.parquet' (FORMAT parquet)`,
  )).toArrow();
}

// The glob finds every file; yr and region become columns.
await s.registerParquet("sales", "sales/**/*.parquet");

// A WHERE on a partition column keeps only the matching directories.
await print(await s.sql("SELECT order_id, yr, region FROM sales WHERE yr = 2029 ORDER BY order_id"));
await print(await s.sql(
  "SELECT region, count(*) AS n FROM sales WHERE yr = 2029 GROUP BY region ORDER BY region",
));

// The same without registering a table: name the glob in the query.
const root = resolve("sales");
await print(await s.sql(
  `SELECT order_id, region FROM read_parquet('${root}/**/*.parquet', hive_partitioning = true)` +
    " ORDER BY order_id",
));

s.close();
```

Output:

<!-- include expected_output.txt -->
```text
order_id	yr	region
4	2029	east
5	2029	east
6	2029	west
region	n
east	2
west	1
order_id	region
1	east
2	east
3	west
4	east
5	east
6	west
```

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The dataset is made in the example itself: one directory per `yr` and `region`, made with `mkdirSync`, each holding a Parquet file of that partition's rows, which `COPY (SELECT ... FROM read_csv('orders.csv') WHERE ...) TO '<file>' (FORMAT parquet)` writes. The Python example writes the same files with pyarrow. Every file must have the same columns in the same types, which reading them all from one CSV file gives.
- The partition columns (`yr`, `region`) come after the data columns, typed from their values: whole numbers as integers, dates as dates, timestamps as timestamps, other text as strings.
- `s.registerParquet` also takes one directory (every Parquet file under it) or a glob such as `sales/yr=2029/*/*.parquet`; `hive_partitioning = false` in `read_parquet` leaves the key columns out.
- A glob that matches no file, and files whose schemas differ, are refused by name.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- How do I read Parquet or CSV files from S3? (rank 31)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)
