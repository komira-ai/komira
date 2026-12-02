import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Ana has two orders and Cy one; Bo and Di have none. Order 13 names
// customer 9, who is not listed, and order 14 has no customer: an empty
// field reads as NULL.
writeFileSync("customers.csv", "id,name\n1,Ana\n2,Bo\n3,Cy\n4,Di\n");
writeFileSync("orders.csv", "order_id,customer_id\n10,1\n11,1\n12,3\n13,9\n14,\n");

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

// NOT EXISTS keeps the customers that have no order.
await print(await s.sql(
  "SELECT c.id AS id, c.name AS name FROM read_csv('customers.csv') AS c" +
    " WHERE NOT EXISTS (SELECT 1 FROM read_csv('orders.csv') AS o WHERE o.customer_id = c.id)" +
    " ORDER BY id",
));

// ANTI JOIN says the same in FROM: each customer with no matching order,
// once, with none of the orders' columns.
await print(await s.sql(
  "SELECT c.id AS id, c.name AS name" +
    " FROM read_csv('customers.csv') AS c ANTI JOIN read_csv('orders.csv') AS o" +
    " ON o.customer_id = c.id ORDER BY id",
));

// A LEFT JOIN, kept where no order matched.
await print(await s.sql(
  "SELECT c.id AS id, c.name AS name" +
    " FROM read_csv('customers.csv') AS c LEFT JOIN read_csv('orders.csv') AS o" +
    " ON o.customer_id = c.id WHERE o.order_id IS NULL ORDER BY id",
));

// NOT IN gives no row here: order 14's customer_id is NULL, and
// x NOT IN (a list that holds a NULL) is never true.
await print(await s.sql(
  "SELECT c.id AS id, c.name AS name FROM read_csv('customers.csv') AS c" +
    " WHERE c.id NOT IN (SELECT customer_id FROM read_csv('orders.csv')) ORDER BY id",
));

// Leave the NULLs out of the list, and NOT IN finds Bo and Di.
await print(await s.sql(
  "SELECT c.id AS id, c.name AS name FROM read_csv('customers.csv') AS c" +
    " WHERE c.id NOT IN (SELECT customer_id FROM read_csv('orders.csv')" +
    " WHERE customer_id IS NOT NULL) ORDER BY id",
));

// The other way round: the orders whose customer is not listed. Order 14's
// NULL matches no customer, so it is kept too.
await print(await s.sql(
  "SELECT o.order_id AS order_id, o.customer_id AS customer_id FROM read_csv('orders.csv') AS o" +
    " WHERE NOT EXISTS (SELECT 1 FROM read_csv('customers.csv') AS c WHERE c.id = o.customer_id)" +
    " ORDER BY order_id",
));

s.close();
