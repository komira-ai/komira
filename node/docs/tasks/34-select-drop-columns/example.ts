import { writeFileSync } from "node:fs";

import { scanCsv, type LazyDataFrame, type Result } from "@komira-ai/komira";

writeFileSync("orders.csv", "order_id,customer,region,amount,note\n1,Ana,east,120,gift\n2,Bo,west,80,rush\n3,Cy,north,200,gift\n");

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

// head(0) answers no row, so it prints the file's column names alone.
await print(await orders.head(0).collect());

// Name the columns you want, in the order you want them.
await print(await orders.select("order_id", "customer", "amount").sort("order_id").collect());

// There is no drop verb: read the column names from the result of head(0),
// leave out the ones to drop and select the rest, in the file's order.
const names = (await (await orders.head(0).collect()).toArrow()).schema.fields.map((f) => f.name);
function without(frame: LazyDataFrame, dropped: string[]): LazyDataFrame {
  return frame.select(names.filter((n) => !dropped.includes(n)));
}
await print(await without(orders, ["region", "note"]).sort("order_id").collect());

// One name is a list of one.
await print(await without(orders, ["note"]).sort("order_id").collect());
