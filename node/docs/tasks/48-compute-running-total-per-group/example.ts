import { writeFileSync } from "node:fs";

import { col, scanCsv, type Result } from "@komira-ai/komira";

// Sales per store and day, not in order. South sells twice on day 2, and
// north's day 4 has no amount: its field is empty, which reads as NULL.
writeFileSync(
  "sales.csv",
  "store,day,amount\nnorth,2,30\nsouth,1,5\nnorth,1,10\nsouth,2,15\nnorth,3,20\nsouth,2,25\nnorth,4,\n",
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

// One running total per store: the window adds each row to the rows before
// it in its partition, in the order of its orderBy. amount breaks the tie
// between south's two day-2 rows, so the order, and each running total, is
// fixed. A NULL amount counts as 0, so its row keeps the total before it.
const sales = scanCsv("sales.csv").withColumns(
  col("amount")
    .fillNull(0)
    .cumSum()
    .over({ partitionBy: "store", orderBy: ["day", "amount"] })
    .alias("running"),
);
await print(await sales.select("store", "day", "amount", "running").sort(["store", "day", "amount"]).collect());

// Rows with equal day count as one step: the largest running total of a
// store's day is the total through that day, which each of that day's rows
// gets, both of south's day-2 rows among them.
await print(
  await sales
    .withColumns(col("running").max().over("store", "day").alias("through_day"))
    .select("store", "day", "amount", "through_day")
    .sort(["store", "day", "amount"])
    .collect(),
);
