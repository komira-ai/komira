import { writeFileSync } from "node:fs";

import { scanCsv, type Result } from "@komira-ai/komira";

writeFileSync("orders.csv", "order_id,customer,amount\n1,Ana,120\n2,Bo,80\n3,Cy,200\n");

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

// head(0) answers no row: the file's column names, in the file's order.
await print(await orders.head(0).collect());

// The columns come out in the order select() names them.
await print(await orders.select("amount", "order_id", "customer").sort("order_id").collect());

// To move one column to the front, name it first, then the others.
await print(await orders.select("customer", "order_id", "amount").sort("order_id").collect());

// A Table already in hand: select() keeps the columns it names, in the order
// it names them, and leaves out a name the Table does not have.
const table = await (await orders.sort("order_id").collect()).toArrow();
const names = table.schema.fields.map((f) => f.name);
for (const order of [["customer", "amount", "order_id"], [...names].sort(), ["amount", "price"]]) {
  const reordered = table.select(order);
  console.log(`${order.join(",")} -> ${reordered.schema.fields.map((f) => f.name).join(",")}`);
}
