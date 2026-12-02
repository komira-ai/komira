import { readdirSync, writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

const s = new Session();

// PARTITION_BY writes one directory per (year, month) pair, with one file in
// each, and answers how many rows it wrote.
await print(await s.sql(
  "COPY (SELECT order_id, amount, year, month FROM read_csv('sales.csv') ORDER BY order_id)" +
    " TO 'sales_by_month' (FORMAT parquet, PARTITION_BY (year, month))",
));

// The files, named relative to the directory.
const files = readdirSync("sales_by_month", { encoding: "utf8", recursive: true })
  .filter((name) => name.endsWith(".parquet"))
  .sort();
for (const name of files) {
  console.log(name);
}

// Read the tree back: the year and month directories become columns again.
await s.registerParquet("back", "sales_by_month/**/*.parquet");
await print(await s.sql("SELECT order_id, amount, year, month FROM back ORDER BY order_id"));

// A WHERE on a partition column reads only the matching directory.
await print(await s.sql("SELECT order_id FROM back WHERE year = 2027 AND month = 1 ORDER BY order_id"));

s.close();
