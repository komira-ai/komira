import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Bo has no order, and order 13 has customer 9, who is not listed.
writeFileSync("customers.csv", "customer_id,name\n1,Ana\n2,Bo\n3,Cy\n");
writeFileSync("orders.csv", "order_id,customer_id,amount\n10,1,120\n11,1,45\n12,3,200\n13,9,70\n");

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

// LEFT JOIN keeps every customer. Bo has no order, so Bo's order columns
// are NULL. Order 13 matches no customer, so it is left out.
await print(await s.sql(
  "SELECT c.name AS name, o.order_id AS order_id, o.amount AS amount" +
    " FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o" +
    " ON o.customer_id = c.customer_id ORDER BY c.name, o.order_id",
));

// Only the unmatched rows: the customers with no order.
await print(await s.sql(
  "SELECT c.name AS name" +
    " FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o" +
    " ON o.customer_id = c.customer_id WHERE o.order_id IS NULL ORDER BY c.name",
));

// count(o.order_id) skips NULLs, so a customer with no order counts 0.
// count(*) counts Bo's one row of NULLs as 1.
await print(await s.sql(
  "SELECT c.name AS name, count(o.order_id) AS n_orders, count(*) AS n_rows" +
    " FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o" +
    " ON o.customer_id = c.customer_id GROUP BY c.name ORDER BY c.name",
));

s.close();
