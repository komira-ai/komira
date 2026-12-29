import { writeFileSync } from "node:fs";

import { col, scanCsv, type Result } from "@komira-ai/komira";

writeFileSync("orders.csv", "order_id,customer,amount\n1,Ana,120\n2,Bo,80\n3,Cy,45\n");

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

// alias gives a column a new name in the result.
await print(await orders.select(
  col("order_id").alias("id"),
  col("customer").alias("name"),
  col("amount").alias("total"),
).sort("id").collect());

// An alias also names a computed column, and the other columns keep their names.
await print(await orders.select(
  "order_id",
  "customer",
  col("amount").mul(2).alias("double_amount"),
).sort("order_id").collect());

// Selecting only some of the columns and renaming each of them gives the
// frame just those, under the new names.
await print(await orders.select(
  col("order_id").alias("x"),
  col("amount").alias("y"),
).sort("x").collect());
