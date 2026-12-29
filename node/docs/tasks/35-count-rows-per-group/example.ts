import { writeFileSync } from "node:fs";

import { col, len, scanCsv, type Result } from "@komira-ai/komira";

// Order 6 has no amount: its field is empty, which reads as NULL.
writeFileSync(
  "orders.csv",
  "order_id,customer,region,amount\n1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n6,Di,east,\n",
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

// groupBy(key).len(name) counts the rows of each key. Sort by the count, and
// break its ties by the key.
await print(await orders.groupBy("region").len("orders").sort(["orders", "region"], [true, false]).collect());

// The two biggest groups: head after the sort.
await print(await orders.groupBy("region").len("orders").sort(["orders", "region"], [true, false]).head(2).collect());

// Two keys: one row per pair that occurs.
await print(await orders.groupBy(["region", "customer"]).len("orders").sort(["region", "customer"]).collect());

// count() of a column counts the values that are not NULL; len() counts rows.
await print(await orders.groupBy("region").agg(
  len().alias("orders"),
  col("amount").count().alias("with_amount"),
).sort("region").collect());

// filter on the counted frame keeps the groups whose count passes a test.
await print(await orders.groupBy("region").len("orders").filter(col("orders").gt(1)).sort("region").collect());
