import { writeFileSync } from "node:fs";

import { col, scanCsv } from "@komira-ai/komira";

writeFileSync("sales.csv", "day_no,sales\n1,10\n2,20\n3,60\n4,40\n5,50\n");

// A row gives a Float64 as a number: write it with one decimal, and a null
// as NULL.
function fixed1(v: unknown): string {
  return v == null ? "NULL" : Number(v).toFixed(1);
}

// The rows in day order: a rolling window reads the rows of the sorted frame.
const sales = scanCsv("sales.csv").sort("day_no");

// The mean over the row and the two before it: with minPeriods 1 the first
// rows average over the rows there are.
const rolled = await (
  await sales.withColumns(col("sales").rollingMean({ windowSize: 3, minPeriods: 1 }).alias("avg3")).collect()
).toArrow();
console.log("day_no\tsales\tavg3");
for (const row of rolled) {
  console.log(`${String(row["day_no"])}\t${String(row["sales"])}\t${fixed1(row["avg3"])}`);
}

// Null until the window is full: without minPeriods a window needs all three
// rows.
const full = await (
  await sales.select("day_no", col("sales").rollingMean({ windowSize: 3 }).alias("avg3")).collect()
).toArrow();
console.log("day_no\tavg3");
for (const row of full) {
  console.log(`${String(row["day_no"])}\t${fixed1(row["avg3"])}`);
}
