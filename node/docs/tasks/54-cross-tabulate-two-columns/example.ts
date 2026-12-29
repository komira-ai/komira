import { writeFileSync } from "node:fs";

import { col, len, lit, scanCsv, when, type Result } from "@komira-ai/komira";

// One row per ticket. No api ticket is high, and no data ticket is low.
writeFileSync("tickets.csv", "team,priority\nweb,high\nweb,low\nweb,high\napi,low\napi,low\ndata,high\n");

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

const tickets = scanCsv("tickets.csv");

// One column per listed priority: the sum of a 1 for each row of that priority
// counts the rows. A pair that never occurs counts 0.
const high = when(col("priority").eq(lit("high"))).then(1).otherwise(0).sum().alias("high");
const low = when(col("priority").eq(lit("low"))).then(1).otherwise(0).sum().alias("low");
await print(await tickets.groupBy("team").agg(high, low).sort("team").collect());

// The same table with each team's total beside it.
await print(await tickets.groupBy("team").agg(high, low, len().alias("total")).sort("team").collect());

// The long form: one row per pair that occurs.
await print(await tickets.groupBy(["team", "priority"]).agg(len().alias("n")).sort(["team", "priority"]).collect());
