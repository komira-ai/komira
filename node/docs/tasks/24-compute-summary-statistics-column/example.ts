import { writeFileSync } from "node:fs";

import { col, len, scanCsv, when, type Result } from "@komira-ai/komira";

// A column with a missing value (an empty cell): the statistics skip it.
writeFileSync("prices.csv", "item,price\na,10\nb,20\nc,20\nd,30\ne,51\nf,\n");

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

// One row of aggregates over the column. nUnique counts a missing value as a
// value of its own, so one is taken off when the column has any.
const price = col("price");
const missing = when(len().gt(price.count())).then(1).otherwise(0);
await print(await scanCsv("prices.csv").select(
  len().alias("rows"),
  price.count().alias("n"),
  price.nUnique().sub(missing).alias("distinct_n"),
  price.min().alias("lo"),
  price.max().alias("hi"),
  price.sum().alias("total"),
  price.mean().alias("mean"),
).collect());
