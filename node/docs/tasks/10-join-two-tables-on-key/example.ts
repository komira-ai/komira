import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Orders 10-12 have a customer. Order 13 has none: customer 4 is not listed.
// Both files have a city column.
writeFileSync("customers.csv", "customer_id,name,city\n1,Ana,Oslo\n2,Bo,Lima\n3,Cy,Rome\n");
writeFileSync("orders.csv", "order_id,customer_id,amount,city\n10,1,120,Oslo\n11,2,80,Bergen\n12,1,45,Oslo\n13,4,200,Rome\n");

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

// JOIN ... ON keeps the rows that match. read_csv reads each file in the
// query itself.
await print(await s.sql(
  "SELECT o.order_id AS order_id, c.name AS name, o.amount AS amount" +
    " FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c" +
    " ON o.customer_id = c.customer_id ORDER BY o.order_id",
));

// LEFT JOIN keeps every order and gives NULL where no customer matches.
await print(await s.sql(
  "SELECT o.order_id AS order_id, c.name AS name" +
    " FROM read_csv('orders.csv') AS o LEFT JOIN read_csv('customers.csv') AS c" +
    " ON o.customer_id = c.customer_id ORDER BY o.order_id",
));

// A name both tables have is told apart by its table alias. Give each an
// output name of its own.
await print(await s.sql(
  "SELECT o.order_id AS order_id, o.city AS order_city, c.city AS customer_city" +
    " FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c" +
    " ON o.customer_id = c.customer_id ORDER BY o.order_id",
));

s.close();
