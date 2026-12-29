import { writeFileSync } from "node:fs";

import { col, scanCsv, type Result } from "@komira-ai/komira";

// Ten order totals; two of them are far from the rest.
const totals = [10, 12, 11, 13, 12, 11, 10, 95, 12, -40];
writeFileSync("orders.csv", "id,total\n" + totals.map((t, i) => `${i + 1},${t}\n`).join(""));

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

// The mean and the population standard deviation, written as
// sqrt(mean(x * x) - mean(x) * mean(x)); an aggregate beside the columns of a
// frame is broadcast to every row.
const total = col("total");
const mean = total.mean();
const variance = total.mul(total).mean().sub(mean.mul(mean));
const sd = variance.sqrt();
// The z-score and the two sides of the rule are columns of every row, the
// aggregates taken over all the rows, before any filter: a filter keeps rows
// and a mean after it would be the mean of the rows kept. The rule compares
// squares, (x - mean)^2 > k^2 * variance, which is |x - mean| > k * sd.
const scored = scanCsv("orders.csv").withColumns(
  total.sub(mean).div(sd).alias("z"),
  total.sub(mean).mul(total.sub(mean)).alias("distance2"),
  variance.alias("variance"),
);

// A z-score rule: flag a value more than 1.5 standard deviations from the
// mean. The z-score is a Float64, which a row gives as a number, and
// toFixed(2) writes it with two decimals.
const flagged = await (
  await scored
    .filter(col("distance2").gt(col("variance").mul(2.25)))
    .select("id", "total", "z")
    .sort("id")
    .collect()
).toArrow();
console.log("id\ttotal\tz");
for (const row of flagged) {
  const id: unknown = row["id"];
  const t: unknown = row["total"];
  const z: unknown = row["z"];
  console.log(`${String(id)}\t${String(t)}\t${Number(z).toFixed(2)}`);
}

// The same rule with a cut-off of 3: no value is that far, so the result
// has its column names and no row.
await print(await scored.filter(col("distance2").gt(col("variance").mul(9))).select("id", "total").sort("id").collect());
