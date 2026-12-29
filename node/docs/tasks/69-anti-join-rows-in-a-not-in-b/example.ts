import { writeFileSync } from "node:fs";

import { col, lit, scanCsv, type Expr, type Result } from "@komira-ai/komira";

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

const customers = scanCsv("customers.csv");
const orders = scanCsv("orders.csv");

// An anti join keeps the customers that have no order, once each, with none
// of the orders' columns.
await print(await customers
  .join(orders, { leftOn: "id", rightOn: "customer_id", how: "anti" })
  .sort("id")
  .collect());

// The same with only the key of the orders, which is all the join reads.
await print(await customers
  .join(orders.select("customer_id"), { leftOn: "id", rightOn: "customer_id", how: "anti" })
  .sort("id")
  .collect());

// A left join, kept where no order matched.
await print(await customers
  .join(orders, { leftOn: "id", rightOn: "customer_id", how: "left" })
  .filter(col("order_id").isNull())
  .select("id", "name")
  .sort("id")
  .collect());

// The customer_id of every order, in a list, with its NULL.
const ordered = [...(await (await orders.select("customer_id").collect()).toArrow())]
  .map((row) => row["customer_id"] as bigint | null);

// SQL's x NOT IN (a list that holds a NULL) is never true; isIn(...).not()
// has no such rule, so the example says it: no row when the list has a NULL.
const notIn = (name: string, list: (bigint | null)[]): Expr =>
  list.includes(null) ? lit(false) : col(name).isIn(list).not();

await print(await customers
  .filter(notIn("id", ordered))
  .sort("id")
  .collect());

// Leave the NULLs out of the list, and the test finds Bo and Di.
await print(await customers
  .filter(notIn("id", ordered.filter((v) => v !== null)))
  .sort("id")
  .collect());

// The other way round: the orders whose customer is not listed. Order 14's
// NULL matches no customer, so it is kept too.
await print(await orders
  .join(customers, { leftOn: "customer_id", rightOn: "id", how: "anti" })
  .sort("order_id")
  .collect());
