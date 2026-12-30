import { writeFileSync } from "node:fs";

import { col, scanCsv, type Result } from "@komira-ai/komira";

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

writeFileSync("days.csv", "id,d\n1,2026-10-01\n2,2026-10-03\n3,2026-11-15\n4,2026-12-25\n");

const days = scanCsv("days.csv");

// The weekday number from the day count since 1970-01-01, a Thursday:
// dt.epoch("d") counts the days, and the remainder after 7 gives the weekday.
// isodow counts Monday as 1 and Sunday as 7; dayofweek counts Sunday as 0.
const weekday = col("d").dt.epoch("d").add(3).rem(7).add(1);
const isodow = weekday.alias("isodow");
const dayofweek = col("d").dt.epoch("d").add(4).rem(7).alias("dayofweek");

// dt.year(), dt.month() and dt.day() read the parts of a date.
await print(await days.select(
  "id",
  col("d").dt.year().alias("year"),
  col("d").dt.month().alias("month"),
  col("d").dt.day().alias("day"),
  isodow,
  dayofweek,
).sort("id").collect());

// The weekday as a name: the dt namespace has no weekday name, so map the
// isodow number to a name in TypeScript.
const NAMES = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"];
const table = await (await days.select("id", isodow).sort("id").collect()).toArrow();
console.log("id\tname");
for (const row of table) {
  console.log(`${String(row["id"])}\t${NAMES[Number(row["isodow"]) - 1] ?? "NULL"}`);
}

// The parts are ordinary values: here, the rows that fall on a weekend.
// The weekday is computed as a column first and the filter reads that column.
await print(await days.withColumns(isodow).filter(col("isodow").gtEq(6)).select("id").sort("id").collect());
