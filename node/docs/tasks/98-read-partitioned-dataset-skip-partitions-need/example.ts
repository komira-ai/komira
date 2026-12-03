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
