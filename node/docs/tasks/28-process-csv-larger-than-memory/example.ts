import { writeFileSync } from "node:fs";

import { Session, col, scanCsv, type Result } from "@komira-ai/komira";

// A stand-in for a big file: 5000 sales rows, id,city,amount.
const cities = ["Oslo", "Lima", "Pune"];
let text = "id,city,amount\n";
for (let i = 1; i <= 5000; i++) {
  text += `${i},${cities[i % 3]},${i % 50}\n`;
}
writeFileSync("sales.csv", text);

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

// memoryLimit caps the bytes the operators of one query may hold.
const s = new Session({ memoryLimit: 256 * 1024 * 1024 });

// scanCsv reads nothing yet. Every collect() reads the file: the filter and
// the group-by run in the engine, and only the small answer comes back.
const sales = scanCsv("sales.csv", { session: s });
await print(
  await sales
    .filter(col("amount").gtEq(10))
    .groupBy("city")
    .agg(col("id").count().alias("n"), col("amount").sum().alias("total"))
    .sort("city")
    .collect(),
);

// The answer's batches are handed over one at a time with for await.
const big = await sales.filter(col("amount").gtEq(40)).select("id", "amount").collect();
let rowsSeen = 0;
let amountSum = 0;
for await (const batch of big) {
  rowsSeen += batch.numRows;
  for (const row of batch) {
    const v: unknown = row["amount"];
    amountSum += Number(v);
  }
}
console.log(rowsSeen, amountSum);

s.close();
