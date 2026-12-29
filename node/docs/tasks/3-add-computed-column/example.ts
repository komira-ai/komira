import { writeFileSync } from "node:fs";

import { col, DataType, scanCsv, type Result } from "@komira-ai/komira";

writeFileSync("orders.csv", "item,qty,spare,price\npen,5,1,2.5\nink,3,0,7.25\npad,4,2,6.0\n");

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

// Each computed column is an expression with an alias in select.
// int + int is an int and int * float is a float. div of two integers
// truncates, so the sum is made a Float64 first, as SQL's / gives a float.
await print(
  await orders
    .select(
      "item",
      col("qty").add(col("spare")).alias("stock"),
      col("price").mul(col("qty")).alias("total"),
      col("qty").add(col("spare")).cast(DataType.Float64).div(2).alias("half"),
    )
    .sort("item")
    .collect(),
);

// withColumns adds a column to the frame, and the next verb can read it.
await print(
  await orders
    .withColumns(col("qty").add(col("spare")).alias("stock"))
    .withColumns(col("stock").mul(2).alias("doubled"))
    .select("item", "stock", "doubled")
    .sort("item")
    .collect(),
);
