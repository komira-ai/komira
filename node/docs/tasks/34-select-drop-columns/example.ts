import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

const s = new Session();

// LIMIT 0 answers no row, so it prints the file's column names alone.
await print(await s.sql("SELECT * FROM read_csv('orders.csv') LIMIT 0"));

// Name the columns you want, in the order you want them.
await print(await s.sql("SELECT order_id, customer, amount FROM read_csv('orders.csv') ORDER BY order_id"));

// * EXCLUDE drops the columns it names and keeps the rest in the file's order.
await print(await s.sql("SELECT * EXCLUDE (region, note) FROM read_csv('orders.csv') ORDER BY order_id"));

// One name may go without the parentheses.
await print(await s.sql("SELECT * EXCLUDE note FROM read_csv('orders.csv') ORDER BY order_id"));

s.close();
