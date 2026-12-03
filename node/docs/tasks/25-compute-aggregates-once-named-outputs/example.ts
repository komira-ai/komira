import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync(
  "orders.csv",
  "order_id,customer,region,amount\n" +
    "1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n6,Cy,north,60\n",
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

// Every aggregate is a select item, and AS names its output column.
await print(await s.sql(
  "SELECT count(*) AS orders, sum(amount) AS revenue," +
    " min(amount) AS smallest, max(amount) AS largest," +
    " count(DISTINCT customer) AS customers FROM read_csv('orders.csv')",
));

// The same per group: the key columns, then the named aggregates.
await print(await s.sql(
  "SELECT region, count(*) AS orders, sum(amount) AS revenue, max(amount) AS largest" +
    " FROM read_csv('orders.csv') GROUP BY region ORDER BY region",
));

s.close();
