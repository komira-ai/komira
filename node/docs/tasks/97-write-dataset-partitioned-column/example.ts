import { mkdirSync, readdirSync, writeFileSync } from "node:fs";

import { col, scanCsv, scanParquet, type Result } from "@komira-ai/komira";

writeFileSync("sales.csv", "order_id,amount,year,month\n1,120,2027,1\n2,40,2027,2\n3,75,2028,1\n4,200,2027,1\n");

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

const sales = scanCsv("sales.csv");

// One file per (year, month) pair, in a year=Y/month=M directory. The
// distinct pairs are found first; each file holds the rows of its pair, with
// the partition columns left out, and sinkParquet answers how many rows it
// wrote.
const pairs = await (await sales.select("year", "month").unique().sort(["year", "month"]).collect()).toArrow();
let written = 0;
for (const pair of pairs) {
  const [year, month] = [Number(pair["year"]), Number(pair["month"])];
  const directory = `sales_by_month/year=${year}/month=${month}`;
  mkdirSync(directory, { recursive: true });
  written += await sales
    .filter(col("year").eq(year).and(col("month").eq(month)))
    .select("order_id", "amount")
    .sort("order_id")
    .sinkParquet(`${directory}/data_0.parquet`);
}
console.log("Count");
console.log(written);

// The files, named relative to the directory.
const files = readdirSync("sales_by_month", { encoding: "utf8", recursive: true })
  .filter((name) => name.endsWith(".parquet"))
  .sort();
for (const name of files) {
  console.log(name);
}

// Read the tree back: the year and month directories become columns again.
const back = scanParquet("sales_by_month/**/*.parquet", { hivePartitioning: true });
await print(await back.select("order_id", "amount", "year", "month").sort("order_id").collect());

// A filter on a partition column reads only the matching directory.
await print(await back.filter(col("year").eq(2027).and(col("month").eq(1))).select("order_id").sort("order_id").collect());
