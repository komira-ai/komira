import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

// A list of strings written as a SQL list: each value quoted, a quote
// inside a value doubled.
function sqlList(values: readonly string[]): string {
  return values.map((v) => "'" + v.replace(/'/g, "''") + "'").join(", ");
}

const wanted = ["east", "north"];
const s = new Session();

// IN keeps the rows whose value is in the list.
await print(await s.sql(
  "SELECT order_id, region FROM read_csv('orders.csv')" +
    ` WHERE region IN (${sqlList(wanted)}) ORDER BY order_id`,
));

// NOT IN keeps the others.
await print(await s.sql(
  "SELECT order_id, region FROM read_csv('orders.csv')" +
    ` WHERE region NOT IN (${sqlList(wanted)}) ORDER BY order_id`,
));

// Numbers work the same way.
const ids = [2, 4, 6];
await print(await s.sql(
  "SELECT order_id, customer FROM read_csv('orders.csv')" +
    ` WHERE order_id IN (${ids.join(", ")}) ORDER BY order_id`,
));

s.close();
