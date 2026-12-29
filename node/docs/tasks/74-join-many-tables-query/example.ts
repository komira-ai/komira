import { writeFileSync } from "node:fs";

import { col, scanCsv, type Result } from "@komira-ai/komira";

// Four small tables: orders point at customers and products, customers at
// regions.
writeFileSync("orders.csv", "order_id,customer_id,product_id,qty\n1,1,10,2\n2,2,11,1\n3,1,11,3\n4,3,10,1\n");
writeFileSync("customers.csv", "customer_id,name,region_id\n1,Ana,100\n2,Bo,200\n3,Cy,100\n");
writeFileSync("products.csv", "product_id,product\n10,pen\n11,ink\n");
writeFileSync("regions.csv", "region_id,region\n100,north\n200,south\n");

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

// One join per extra table, each on a key of a table already joined.
const joined = scanCsv("orders.csv")
  .join(scanCsv("customers.csv"), { on: "customer_id" })
  .join(scanCsv("products.csv"), { on: "product_id" })
  .join(scanCsv("regions.csv"), { on: "region_id" });

await print(await joined.select("order_id", "name", "product", "region", "qty").sort("order_id").collect());

// The joined rows are a frame like any other: here, the units sold per
// region and product.
await print(
  await joined
    .groupBy(["region", "product"])
    .agg(col("qty").sum().alias("units"))
    .sort(["region", "product"])
    .collect(),
);
