import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Order 6 has no amount: its field is empty, which reads as NULL.
writeFileSync(
  "orders.csv",
  "order_id,customer,region,amount\n1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n6,Di,east,\n",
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

// count(*) counts the rows of each GROUP BY key. Sort by the count, and
// break its ties by the key.
await print(await s.sql(
  "SELECT region, count(*) AS orders FROM read_csv('orders.csv')" +
    " GROUP BY region ORDER BY orders DESC, region",
));

// The two biggest groups: LIMIT after the sort.
await print(await s.sql(
  "SELECT region, count(*) AS orders FROM read_csv('orders.csv')" +
    " GROUP BY region ORDER BY orders DESC, region LIMIT 2",
));

// Two keys: one row per pair that occurs.
await print(await s.sql(
  "SELECT region, customer, count(*) AS orders FROM read_csv('orders.csv')" +
    " GROUP BY region, customer ORDER BY region, customer",
));

// count(amount) counts the values that are not NULL; count(*) counts rows.
await print(await s.sql(
  "SELECT region, count(*) AS orders, count(amount) AS with_amount FROM read_csv('orders.csv')" +
    " GROUP BY region ORDER BY region",
));

// HAVING keeps the groups whose count passes a test.
await print(await s.sql(
  "SELECT region, count(*) AS orders FROM read_csv('orders.csv')" +
    " GROUP BY region HAVING count(*) > 1 ORDER BY region",
));

s.close();
