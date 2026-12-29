import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Order 6 has no region: its field is empty, which reads as NULL.
writeFileSync(
  "orders.csv",
  "order_id,customer,region\n1,Ana,east\n2,Bo,west\n3,Ana,east\n4,Cy,north\n5,Bo,west\n6,Di,\n",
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

// DISTINCT keeps one row per value, NULL among them, sorted for a stable
// order.
await print(await s.sql("SELECT DISTINCT region FROM read_csv('orders.csv') ORDER BY region"));

// count(DISTINCT ...) is how many values there are, NULL not counted.
await print(await s.sql("SELECT count(DISTINCT region) AS regions FROM read_csv('orders.csv')"));

// Over two columns, DISTINCT keeps one row per pair that occurs.
await print(await s.sql(
  "SELECT DISTINCT customer, region FROM read_csv('orders.csv') ORDER BY customer",
));

// The values as a TypeScript array: a string per value, null for NULL.
const table = await (await s.sql("SELECT DISTINCT region FROM read_csv('orders.csv') ORDER BY region")).toArrow();
const regions: unknown[] = table.toArray().map((row) => row["region"]);
console.log(JSON.stringify(regions));

s.close();
