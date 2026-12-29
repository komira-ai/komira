import { writeFileSync } from "node:fs";

import { col, len, lit, scanCsv, type Result } from "@komira-ai/komira";

// Item 3 has no score: its field is empty, which reads as NULL.
writeFileSync("items.csv", "id,region,score\n1,east,9\n2,west,7\n3,east,\n4,north,5\n5,west,8\n");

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

const items = scanCsv("items.csv");

// len() counts rows; count() of a column counts the rows where it is not NULL.
await print(await items.select(len().alias("n"), col("score").count().alias("scored")).collect());

// Per group: groupBy and len() in agg, sorted by the key.
await print(await items.groupBy("region").agg(len().alias("n")).sort("region").collect());

// The rows that pass a filter: no row passes, and the count is one row, 0.
await print(await items.filter(col("score").gt(100)).select(len().alias("n")).collect());

// A result already in hand: its Table's numRows is how many rows it holds.
const east = await (await items.filter(col("region").eq(lit("east"))).select("id").collect()).toArrow();
console.log(`east rows: ${east.numRows}`);
