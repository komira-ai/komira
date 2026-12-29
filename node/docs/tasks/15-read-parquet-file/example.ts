import { writeFileSync } from "node:fs";

import { col, scanCsv, scanParquet, type Result } from "@komira-ai/komira";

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

// A small Parquet file to read: a CSV with an empty field for Cy's score is
// scanned and written with sinkParquet, which resolves with the number of
// rows written. An empty field is a null, which Parquet stores as a null.
writeFileSync("people.csv", "id,name,score\n3,Cy,\n1,Ana,9\n2,Bo,7\n");
console.log("Count");
console.log(await scanCsv("people.csv").sinkParquet("people.parquet"));

// scanParquet names the file. A null in the file reads as NULL.
const people = scanParquet("people.parquet");
await print(await people.sort("id").collect());

// Choose the columns with select.
await print(await people.select("name").sort("name").collect());

// The number of rows of the file.
await print(await people.select(col("id").count().alias("n")).collect());
