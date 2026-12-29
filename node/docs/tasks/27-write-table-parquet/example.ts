import { writeFileSync } from "node:fs";

import { col, lit, scanCsv, scanParquet, type Result } from "@komira-ai/komira";

writeFileSync("orders.csv", "order_id,customer,amount\n1,Ana,120\n2,Bo,40\n3,Ana,75\n4,Cy,200\n");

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

// sinkParquet runs the frame and writes its rows to one Parquet file, in the
// frame's order. It resolves with the number of rows written.
const big = scanCsv("orders.csv")
  .filter(col("amount").gtEq(75))
  .sort("order_id")
  .select("order_id", "customer", "amount");
console.log("Count");
console.log(await big.sinkParquet("big_orders.parquet"));

// Read the file back to check it: scanParquet reads it as a frame.
const back = scanParquet("big_orders.parquet");
await print(await back.sort("order_id").collect());
await print(
  await back.groupBy("customer").agg(col("amount").sum().alias("total")).sort("customer").collect(),
);

// compression picks the codec of the file.
console.log("Count");
console.log(
  await back
    .filter(col("customer").eq(lit("Ana")))
    .sort("order_id")
    .sinkParquet("ana.parquet", { compression: "zstd" }),
);
await print(await scanParquet("ana.parquet").sort("order_id").collect());
