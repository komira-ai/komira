import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Order 5 has no amount: an empty field, read as NULL.
writeFileSync("orders.csv", "order_id,customer,amount\n1,Ana,120\n2,Bo,80\n3,Cy,45\n4,Ana,200\n5,Bo,\n");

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

// CASE WHEN tries the branches in order; ELSE covers the rest.
await print(await s.sql(
  "SELECT order_id, amount," +
    " CASE WHEN amount >= 100 THEN 'large'" +
    " WHEN amount >= 50 THEN 'medium'" +
    " WHEN amount IS NULL THEN 'unknown'" +
    " ELSE 'small' END AS size" +
    " FROM read_csv('orders.csv') ORDER BY order_id",
));

// Without the IS NULL branch, a NULL amount matches no WHEN, so ELSE takes it.
await print(await s.sql(
  "SELECT order_id, amount," +
    " CASE WHEN amount >= 100 THEN 'large'" +
    " WHEN amount >= 50 THEN 'medium'" +
    " ELSE 'small' END AS size" +
    " FROM read_csv('orders.csv') ORDER BY order_id",
));

s.close();
