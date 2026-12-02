import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

const s = new Session();

// The columns you want in SELECT, the condition in WHERE.
await print(await s.sql(
  "SELECT order_id, customer, amount FROM read_csv('orders.csv')" +
    " WHERE amount > 100 ORDER BY order_id",
));

// Several conditions, and a list of allowed values.
await print(await s.sql(
  "SELECT order_id, region FROM read_csv('orders.csv')" +
    " WHERE amount >= 45 AND region IN ('east', 'north') ORDER BY order_id",
));

// Conditions on two columns, one column selected.
await print(await s.sql(
  "SELECT order_id FROM read_csv('orders.csv')" +
    " WHERE region = 'west' AND amount > 100 ORDER BY order_id",
));

s.close();
