import { writeFileSync } from "node:fs";

import { concat, len, lit, scanCsv, type Result } from "@komira-ai/komira";

// Two small CSV files with the same columns. An empty field reads as NULL.
writeFileSync("jan.csv", "id,name,amt\n1,Ana,9\n2,Bo,7\n");
writeFileSync("feb.csv", "id,name,amt\n3,Cy,4\n4,Di,\n");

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

const jan = scanCsv("jan.csv");
const feb = scanCsv("feb.csv");

// concat stacks the rows of one frame after the rows of the other. The
// columns match by position, so each frame lists them in the same order.
await print(await concat([jan, feb]).sort("id").collect());

// Tag each row with the table it came from.
const tagged = concat([
  jan.select(lit("jan").alias("month"), "id", "name", "amt"),
  feb.select(lit("feb").alias("month"), "id", "name", "amt"),
]);
await print(await tagged.sort("id").collect());

// concat keeps every row, unique drops the rows that repeat. Here a file is
// stacked on itself.
const twice = concat([jan, jan]);
await print(await twice.select(len().alias("union_all_rows")).collect());
await print(await twice.unique().select(len().alias("union_rows")).collect());
