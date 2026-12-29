import { writeFileSync } from "node:fs";

import { col, lit, scanCsv, when, type Result } from "@komira-ai/komira";

// Order 5 has no amount: an empty field, read as NULL.
writeFileSync("orders.csv", "order_id,customer,amount\n1,Ana,120\n2,Bo,80\n3,Cy,45\n4,Ana,200\n5,Bo,\n");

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

// when(...).then(...) tries the branches in order; otherwise covers the rest.
await print(await orders.select(
  "order_id",
  "amount",
  when(col("amount").gtEq(100)).then(lit("large"))
    .when(col("amount").gtEq(50)).then(lit("medium"))
    .when(col("amount").isNull()).then(lit("unknown"))
    .otherwise(lit("small"))
    .alias("size"),
).sort("order_id").collect());

// Without the isNull branch, a null amount matches no when, so otherwise takes it.
await print(await orders.select(
  "order_id",
  "amount",
  when(col("amount").gtEq(100)).then(lit("large"))
    .when(col("amount").gtEq(50)).then(lit("medium"))
    .otherwise(lit("small"))
    .alias("size"),
).sort("order_id").collect());
