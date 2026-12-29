import { writeFileSync } from "node:fs";

import { DataType, col, scanCsv, type Result } from "@komira-ai/komira";

// count and level hold text that is not a number, and sensor d has empty
// fields.
writeFileSync("readings.csv", "sensor,count,level\na,12,12.5\nb,oops,n/a\nc,7,7\nd,,\ne,3,3.25\n");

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

const readings = scanCsv("readings.csv");

// The columns read as text.
await print(await readings.select("sensor", "count", "level").sort("sensor").collect());

// cast with strict false makes a value that is not a number null: count is
// read as 64-bit integers and level as doubles.
const numbers = readings.select(
  "sensor",
  col("count").cast(DataType.Int64, false),
  col("level").cast(DataType.Float64, false),
);
await print(await numbers.sort("sensor").collect());

// The converted columns are numbers, so they aggregate: nulls are skipped.
// The mean, a double, is written with two decimals.
const totals = await (await numbers.select(
  col("count").sum().alias("count_sum"),
  col("level").mean().alias("level_mean"),
).collect()).toArrow();
for (const row of totals) {
  const sum: unknown = row["count_sum"];
  const mean: unknown = row["level_mean"];
  console.log(`${String(sum)} ${Number(mean).toFixed(2)}`);
}
