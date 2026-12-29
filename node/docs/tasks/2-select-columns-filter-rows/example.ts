import { writeFileSync } from "node:fs";

import { col, lit, scanCsv, type Result } from "@komira-ai/komira";

writeFileSync(
  "orders.csv",
  "order_id,customer,region,amount\n1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n",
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

// The columns you want in select, the condition in filter.
await print(await orders.filter(col("amount").gt(100)).sort("order_id").select("order_id", "customer", "amount").collect());

// Several conditions, and a list of allowed values.
await print(
  await orders
    .filter(col("amount").gtEq(45).and(col("region").isIn(["east", "north"])))
    .sort("order_id")
    .select("order_id", "region")
    .collect(),
);

// Conditions on two columns, one column selected.
await print(
  await orders
    .filter(col("region").eq(lit("west")).and(col("amount").gt(100)))
    .sort("order_id")
    .select("order_id")
    .collect(),
);
