import { mkdirSync, readdirSync, writeFileSync } from "node:fs";

import { scanCsv, scanParquet, type Result } from "@komira-ai/komira";

// A folder of CSV files with the same columns.
mkdirSync("sales");
writeFileSync("sales/jan.csv", "order_id,item,qty\n1,apple,3\n2,pear,5\n");
writeFileSync("sales/feb.csv", "order_id,item,qty\n3,apple,2\n4,fig,7\n5,pear,1\n");
writeFileSync("sales/mar.csv", "order_id,item,qty\n6,fig,4\n");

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

// One Parquet file per CSV file: sinkParquet writes the rows scanCsv reads,
// and resolves with how many it wrote.
mkdirSync("parquet");
for (const name of readdirSync("sales").filter((n) => n.endsWith(".csv")).sort()) {
  const dest = name.replace(/\.csv$/, ".parquet");
  const count = await scanCsv(`sales/${name}`).sinkParquet(`parquet/${dest}`);
  console.log(`${name} -> ${dest} ${count} rows`);
}

// Read one of the new files back.
await print(await scanParquet("parquet/feb.parquet").sort("order_id").collect());
