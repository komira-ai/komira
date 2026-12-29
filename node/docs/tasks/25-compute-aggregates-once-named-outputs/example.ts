import { writeFileSync } from "node:fs";

import { col, len, scanCsv, type Result } from "@komira-ai/komira";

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

const orders = scanCsv("orders.csv");

// Every aggregate is an expression in select(), and alias() names its output
// column.
await print(
  await orders
    .select(
      len().alias("orders"),
      col("amount").sum().alias("revenue"),
      col("amount").min().alias("smallest"),
      col("amount").max().alias("largest"),
      col("customer").nUnique().alias("customers"),
    )
    .collect(),
);

// The same per group: the key columns, then the named aggregates.
await print(
  await orders
    .groupBy("region")
    .agg(
      len().alias("orders"),
      col("amount").sum().alias("revenue"),
      col("amount").max().alias("largest"),
    )
    .sort("region")
    .collect(),
);
