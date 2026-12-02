import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

const s = new Session();

// LIMIT 0 answers no row: the file's column names, in the file's order.
await print(await s.sql("SELECT * FROM read_csv('orders.csv') LIMIT 0"));

// The columns come out in the order SELECT names them.
await print(await s.sql("SELECT amount, order_id, customer FROM read_csv('orders.csv') ORDER BY order_id"));

// To move one column to the front, name it first, then the others.
await print(await s.sql("SELECT customer, order_id, amount FROM read_csv('orders.csv') ORDER BY order_id"));

// A Table already in hand: select() keeps the columns it names, in the order
// it names them, and leaves out a name the Table does not have.
const table = await (await s.sql("SELECT * FROM read_csv('orders.csv') ORDER BY order_id")).toArrow();
const names = table.schema.fields.map((f) => f.name);
for (const order of [["customer", "amount", "order_id"], [...names].sort(), ["amount", "price"]]) {
  const reordered = table.select(order);
  console.log(`${order.join(",")} -> ${reordered.schema.fields.map((f) => f.name).join(",")}`);
}

s.close();
