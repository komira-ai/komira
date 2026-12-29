import { mkdirSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";

import { col, len, lit, scanCsv, scanParquet, type Result } from "@komira-ai/komira";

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

// A Hive-partitioned dataset: one directory per yr and region, each holding a
// Parquet file of that partition's rows, which sinkParquet writes from a CSV
// file.
writeFileSync(
  "orders.csv",
  "order_id,amount,yr,region\n1,120,2028,east\n2,80,2028,east\n3,45,2028,west\n" +
    "4,200,2029,east\n5,150,2029,east\n6,60,2029,west\n",
);
const orders = scanCsv("orders.csv");
for (const [yr, region] of [[2028, "east"], [2028, "west"], [2029, "east"], [2029, "west"]]) {
  const folder = `sales/yr=${yr}/region=${region}`;
  mkdirSync(folder, { recursive: true });
  await orders
    .filter(col("yr").eq(yr).and(col("region").eq(lit(region))))
    .select("order_id", "amount")
    .sinkParquet(`${folder}/part-0.parquet`);
}

// The glob finds every file; with hivePartitioning, yr and region become
// columns.
const sales = scanParquet("sales/**/*.parquet", { hivePartitioning: true });

// A filter on a partition column keeps only the matching directories.
await print(await sales.filter(col("yr").eq(2029)).select("order_id", "yr", "region").sort("order_id").collect());
await print(await sales.filter(col("yr").eq(2029)).groupBy("region").agg(len().alias("n")).sort("region").collect());

// The same with the glob given as an absolute path.
const root = resolve("sales");
await print(await scanParquet(`${root}/**/*.parquet`, { hivePartitioning: true }).select("order_id", "region").sort("order_id").collect());
