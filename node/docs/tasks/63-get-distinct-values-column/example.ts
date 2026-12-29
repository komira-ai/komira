import { writeFileSync } from "node:fs";

import { col, scanCsv, type Result } from "@komira-ai/komira";

// Order 6 has no region: its field is empty, which reads as null.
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

const orders = scanCsv("orders.csv");

// unique keeps one row per value, null among them; sort puts null last for a
// stable order.
const regions = orders.select("region").unique().sort("region", false, true);
await print(await regions.collect());

// How many values there are: count() skips null, so the null is not counted.
await print(await orders.unique("region").select(col("region").count().alias("regions")).collect());

// Over two columns, unique keeps one row per pair that occurs.
await print(await orders.select("customer", "region").unique().sort("customer").collect());

// The values as a TypeScript array: a string per value, null for null.
const table = await (await regions.collect()).toArrow();
const values: unknown[] = table.toArray().map((row) => row["region"]);
console.log(JSON.stringify(values));
