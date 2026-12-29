import { writeFileSync } from "node:fs";

import { col, len, lit, scanCsv, when, type Result } from "@komira-ai/komira";

writeFileSync("scores.csv", "id,score\n1,95\n2,72\n3,58\n4,88\n5,41\n6,79\n7,100\n");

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

const scores = scanCsv("scores.csv");

// when/then/otherwise gives each range a label. It takes the first branch
// that holds, so the highest range comes first.
const grade = when(col("score").gtEq(90))
  .then(lit("A"))
  .when(col("score").gtEq(70))
  .then(lit("B"))
  .otherwise(lit("C"))
  .alias("grade");
await print(await scores.select("id", grade).sort("id").collect());

// Bins of equal width, here 20: score minus its remainder is the bin's start.
const lo = col("score").sub(col("score").rem(20)).alias("lo");
await print(await scores.select(lo).groupBy("lo").agg(len().alias("n")).sort("lo").collect());
