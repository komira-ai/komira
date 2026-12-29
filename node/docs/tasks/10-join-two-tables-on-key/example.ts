import { writeFileSync } from "node:fs";

import { col, scanCsv, type Result } from "@komira-ai/komira";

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

const orders = scanCsv("orders.csv");
const customers = scanCsv("customers.csv");

// join keeps the rows that match on the key, an inner join. The key of both
// files is customer_id; it is one column in the result.
await print(
  await orders
    .join(customers, { on: "customer_id" })
    .select("order_id", "name", "amount")
    .sort("order_id")
    .collect(),
);

// how: "left" keeps every order and gives NULL where no customer matches.
await print(
  await orders
    .join(customers, { on: "customer_id", how: "left" })
    .select("order_id", "name")
    .sort("order_id")
    .collect(),
);

// A name both tables have is kept for the left table's column, and the right
// table's column takes the suffix. Give each an output name of its own.
await print(
  await orders
    .join(customers, { on: "customer_id", suffix: "_customer" })
    .select("order_id", col("city").alias("order_city"), col("city_customer").alias("customer_city"))
    .sort("order_id")
    .collect(),
);
