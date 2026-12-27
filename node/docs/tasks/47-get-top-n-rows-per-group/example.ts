import { writeFileSync } from "node:fs";

import { col, scanCsv, type Result } from "@komira-ai/komira";

// Sales per rep, in three regions.
writeFileSync(
  "sales.csv",
  "region,rep,amount\neast,Ana,120\neast,Bo,80\neast,Cy,200\neast,Di,150\n" +
    "west,Ed,90\nwest,Flo,60\nwest,Gus,300\nnorth,Hal,50\n",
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

const sales = scanCsv("sales.csv");

// Rank the rows of each region by amount, highest first, and keep ranks up
// to 2. The amounts of a region are distinct, so the "min" rank numbers its
// rows 1, 2, ... The rank is a column first, and the filter reads that
// column.
await print(
  await sales
    .withColumns(col("amount").rank("min", true).over("region").alias("place"))
    .filter(col("place").ltEq(2))
    .select("region", "rep", "amount")
    .sort(["region", "amount"], [false, true])
    .collect(),
);

// The same rows by a running count of each region's rows in the order of
// amount, highest first, keeping the first two.
await print(
  await sales
    .withColumns(col("amount").cumCount().over({ partitionBy: "region", orderBy: "amount", descending: true }).alias("place"))
    .filter(col("place").ltEq(2))
    .select("region", "rep", "amount")
    .sort(["region", "amount"], [false, true])
    .collect(),
);
