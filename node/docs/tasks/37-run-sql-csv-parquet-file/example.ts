import { writeFileSync } from "node:fs";

import { col, len, scanCsv, scanParquet, type Result } from "@komira-ai/komira";

// A CSV file to query.
writeFileSync("sales.csv", "id,region,amount\n1,east,120\n2,west,80\n3,east,45\n4,north,200\n5,west,150\n");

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

// A Parquet file to query, written from a frame of a small CSV file: the
// write resolves with the number of rows it wrote.
writeFileSync("targets.csv", "region,target\neast,100\nwest,100\nnorth,150\n");
console.log("Count");
console.log(await scanCsv("targets.csv").sinkParquet("targets.parquet"));

// scanCsv reads a CSV file as a frame; group it by region and name the
// aggregates.
const sales = scanCsv("sales.csv");
await print(
  await sales
    .groupBy("region")
    .agg(len().alias("orders"), col("amount").min().alias("smallest"), col("amount").max().alias("biggest"))
    .sort("region")
    .collect(),
);

// scanParquet reads a Parquet file as a frame.
const targets = scanParquet("targets.parquet");
await print(await targets.sort("region").collect());

// Two files join as two frames: join on the key, then keep the rows over
// their region's target.
await print(
  await sales
    .join(targets, { on: "region", how: "inner" })
    .filter(col("amount").gt(col("target")))
    .select("id", "region", "amount", "target")
    .sort("id")
    .collect(),
);

// A frame is a query you can keep building on: filter it, then select from it.
await print(await sales.filter(col("amount").gt(100)).select("id", "amount").sort("id").collect());
