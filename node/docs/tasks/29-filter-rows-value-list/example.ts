import { writeFileSync } from "node:fs";

import { col, scanCsv, type Result } from "@komira-ai/komira";

writeFileSync(
  "orders.csv",
  "order_id,customer,region,amount\n1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n6,Cy,south,60\n",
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

const wanted = ["east", "north"];
const orders = scanCsv("orders.csv");

// isIn keeps the rows whose value is in the list.
await print(await orders
  .filter(col("region").isIn(wanted))
  .select("order_id", "region")
  .sort("order_id")
  .collect());

// not() on the test keeps the others.
await print(await orders
  .filter(col("region").isIn(wanted).not())
  .select("order_id", "region")
  .sort("order_id")
  .collect());

// Numbers work the same way.
const ids = [2, 4, 6];
await print(await orders
  .filter(col("order_id").isIn(ids))
  .select("order_id", "customer")
  .sort("order_id")
  .collect());
