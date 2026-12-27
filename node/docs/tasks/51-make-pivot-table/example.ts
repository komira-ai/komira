import { writeFileSync } from "node:fs";

import { col, lit, scanCsv, when, type Result } from "@komira-ai/komira";

// south sells only caps, a product the wide tables below do not list.
writeFileSync(
  "sales.csv",
  "region,product,amount\neast,pen,10\neast,ink,5\nwest,pen,7\nwest,pen,3\nnorth,ink,9\nsouth,cap,4\n",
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

const sales = scanCsv("sales.csv");

// The amount of one product: null on every other row.
const amountOf = (product: string) => when(col("product").eq(lit(product))).then(col("amount")).otherwise(null);

// The sum of the product's amounts, or null where the group has none: a sum
// over no value is 0 in the frame, where SQL's is NULL.
const sumOf = (product: string) =>
  when(amountOf(product).count().gt(0)).then(amountOf(product).sum()).otherwise(null).alias(product);

// One new column per listed product, one output row per region: the sum of
// the product's amounts. A pair that never occurs is null.
await print(await sales.groupBy("region").agg(sumOf("pen"), sumOf("ink")).sort("region").collect());

// count instead of sum: a pair that never occurs counts 0.
await print(await sales.groupBy("region").agg(
  amountOf("pen").count().alias("pen"),
  amountOf("ink").count().alias("ink"),
).sort("region").collect());

// The same table with otherwise(0) on each conditional sum, which turns a
// missing pair into 0.
const zeroOf = (product: string) => when(col("product").eq(lit(product))).then(col("amount")).otherwise(0);
await print(await sales.groupBy("region").agg(
  zeroOf("pen").sum().alias("pen"),
  zeroOf("ink").sum().alias("ink"),
).sort("region").collect());
