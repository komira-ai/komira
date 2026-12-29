import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync(
  "orders.csv",
  "order_id,region,amount\n1,east,120.5\n2,west,80.0\n3,east,45.25\n4,north,200.0\n5,west,150.5\n",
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

// GROUP BY the column, sum() the other, ORDER BY to fix the row order.
// The sum of a float column is a float.
await print(await s.sql(
  "SELECT region, sum(amount) AS total FROM read_csv('orders.csv')" +
    " GROUP BY region ORDER BY region",
));

// Several aggregates in one pass, each named.
await print(await s.sql(
  "SELECT region, count(*) AS orders, sum(amount) AS total, max(amount) AS largest" +
    " FROM read_csv('orders.csv') GROUP BY region ORDER BY region",
));

s.close();
