import { writeFileSync } from "node:fs";

import { col, len, scanCsv, type Result } from "@komira-ai/komira";

writeFileSync(
  "orders.csv",
  "order_id,region,amount\n1,east,120.5\n2,west,80.0\n3,east,45.25\n4,north,200.0\n5,west,150.5\n",
);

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

const orders = scanCsv("orders.csv");

// groupBy the column, sum() the other, sort to fix the row order.
// The sum of a float column is a float.
await print(await orders.groupBy("region").agg(col("amount").sum().alias("total")).sort("region").collect());

// Several aggregates in one pass, each named.
await print(
  await orders
    .groupBy("region")
    .agg(len().alias("orders"), col("amount").sum().alias("total"), col("amount").max().alias("largest"))
    .sort("region")
    .collect(),
);
