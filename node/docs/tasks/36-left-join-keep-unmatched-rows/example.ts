import { writeFileSync } from "node:fs";

import { col, len, scanCsv, type Result } from "@komira-ai/komira";

// Bo has no order, and order 13 has customer 9, who is not listed.
writeFileSync("customers.csv", "customer_id,name\n1,Ana\n2,Bo\n3,Cy\n");
writeFileSync("orders.csv", "order_id,customer_id,amount\n10,1,120\n11,1,45\n12,3,200\n13,9,70\n");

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

const customers = scanCsv("customers.csv");
const orders = scanCsv("orders.csv");

// A left join keeps every customer. Bo has no order, so Bo's order columns
// are null. Order 13 matches no customer, so it is left out.
const joined = customers.join(orders, { on: "customer_id", how: "left" });
await print(await joined.select("name", "order_id", "amount").sort(["name", "order_id"]).collect());

// Only the unmatched rows: the customers with no order.
await print(await joined.filter(col("order_id").isNull()).select("name").sort("name").collect());

// count() of order_id skips nulls, so a customer with no order counts 0.
// len() counts Bo's one row of nulls as 1.
await print(
  await joined
    .groupBy("name")
    .agg(col("order_id").count().alias("n_orders"), len().alias("n_rows"))
    .sort("name")
    .collect(),
);
