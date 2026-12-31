import { writeFileSync } from "node:fs";

import { col, concat, files, len, scanCsv, scanParquet, type Result } from "@komira-ai/komira";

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

// Prints the number of rows a sink wrote under the column name Count.
async function written(rows: Promise<number>): Promise<void> {
  console.log("Count");
  console.log(String(await rows));
}

// The same rows in CSV files, one per month, all with the same columns, and
// a file that does not match the pattern.
writeFileSync("sales_jan.csv", "id,name,amt\n1,a,25\n2,b,35\n");
writeFileSync("sales_feb.csv", "id,name,amt\n3,c,15\n4,d,10\n");
writeFileSync("sales_mar.csv", "id,name,amt\n5,e,5\n6,f,45\n");
writeFileSync("notes.csv", "id,name,amt\n9,skip,90\n");

// Each CSV file is written as a Parquet file of the same name.
await written(scanCsv("sales_jan.csv").sinkParquet("sales_jan.parquet"));
await written(scanCsv("sales_feb.csv").sinkParquet("sales_feb.parquet"));
await written(scanCsv("sales_mar.csv").sinkParquet("sales_mar.parquet"));
await written(scanCsv("notes.csv").sinkParquet("notes.parquet"));

// Parquet: the pattern goes in the path, and every file it matches reads as
// one frame. notes.parquet does not match.
const sales = scanParquet("./sales_*.parquet");
await print(await sales.select("id", "name", "amt").sort("id").collect());

// The files read as one frame, so an aggregate runs over all of them.
await print(await sales.select(len().alias("n"), col("amt").sum().alias("total")).collect());

// A files source with the pattern reads the same files.
await print(await scanParquet(files("./sales_*.parquet")).select(len().alias("n")).collect());

// CSV: name each file and stack the frames with concat.
const months = concat([scanCsv("sales_jan.csv"), scanCsv("sales_feb.csv"), scanCsv("sales_mar.csv")]);
await print(await months.select("id", "name", "amt").sort("id").collect());
