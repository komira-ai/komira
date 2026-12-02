import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync("orders.csv", "order_id,customer,amount\n1,Ana,120\n2,Bo,80\n3,Cy,45\n");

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

// AS gives a column a new name in the result.
await print(await s.sql(
  "SELECT order_id AS id, customer AS name, amount AS total" +
    " FROM read_csv('orders.csv') ORDER BY id",
));

// An alias also names a computed column, and the other columns keep their names.
await print(await s.sql(
  "SELECT order_id, customer, amount * 2 AS double_amount" +
    " FROM read_csv('orders.csv') ORDER BY order_id",
));

// A column list after a subquery's alias renames its columns by position.
await print(await s.sql(
  "SELECT x, y FROM (SELECT order_id, amount FROM read_csv('orders.csv')) d (x, y)" +
    " ORDER BY x",
));

s.close();
