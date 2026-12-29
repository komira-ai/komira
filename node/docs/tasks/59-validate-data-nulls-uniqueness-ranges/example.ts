import { writeFileSync } from "node:fs";

import { col, len, scanCsv, type LazyDataFrame, type Result } from "@komira-ai/komira";

// A missing age, a missing name, an id used twice, ages outside 0..120, and
// one at 120. An empty field reads as NULL.
writeFileSync(
  "people.csv",
  "id,name,age\n1,Ana,34\n2,Bo,\n3,Cy,29\n3,Di,150\n5,,41\n6,Ed,-2\n7,Flo,120\n",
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

const people = scanCsv("people.csv");

// One frame per rule; each counts the rows that break it, and 0 means the
// rule holds.
const checks: [string, LazyDataFrame][] = [
  ["id is null", people.filter(col("id").isNull()).select(len().alias("bad"))],
  ["name is null", people.filter(col("name").isNull()).select(len().alias("bad"))],
  ["age is null", people.filter(col("age").isNull()).select(len().alias("bad"))],
  [
    "age outside 0..120",
    people.filter(col("age").lt(0).or(col("age").gt(120))).select(len().alias("bad")),
  ],
  [
    "id repeated",
    people.groupBy("id").agg(len().alias("n")).filter(col("n").gt(1)).select(len().alias("bad")),
  ],
];

// len() is a 64-bit integer, which a row gives as a bigint.
for (const [rule, frame] of checks) {
  const table = await (await frame.collect()).toArrow();
  const bad: unknown = table.get(0)?.["bad"];
  console.log(`${bad === 0n ? "ok  " : "FAIL"} ${rule}: ${String(bad)}`);
}

// The rows that break the null and range rules, not just their count.
await print(await people
  .filter(col("name").isNull().or(col("age").isNull()).or(col("age").lt(0)).or(col("age").gt(120)))
  .select("id", "name", "age")
  .sort(["id", "name"])
  .collect());

// The rows whose id is used more than once, from a window count.
await print(await people
  .withColumns(col("id").count().over("id").alias("n"))
  .filter(col("n").gt(1))
  .select("id", "name", "age")
  .sort(["id", "name"])
  .collect());
