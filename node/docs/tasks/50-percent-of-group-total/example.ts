import { writeFileSync } from "node:fs";

import { DataType, col, scanCsv, type Result } from "@komira-ai/komira";

writeFileSync(
  "sales.csv",
  "region,rep,amount\neast,Ana,120\neast,Bo,80\nwest,Cy,50\nwest,Di,150\nwest,Ed,100\nnorth,Flo,200\n",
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

// sum().over("region") is each row's group total, beside the row, and the
// division reads it in the same select. div of two integers truncates, so the
// amount is made a Float64 first, as SQL's amount * 100.0 is a DOUBLE.
// round() gives a whole percent, a Float64, which the cast makes an integer.
const total = col("amount").sum().over("region");
const amount100 = col("amount").cast(DataType.Float64).mul(100);
await print(
  await sales
    .select(
      "region",
      "rep",
      "amount",
      total.alias("total"),
      amount100.div(total).round(0).cast(DataType.Int64).alias("pct"),
    )
    .sort(["region", "rep"])
    .collect(),
);

// The percent with its decimals, a Float64, rounded to one decimal when
// printing: a row gives a Float64 as a number, and toFixed(1) writes it.
const shares = await (
  await sales.select("rep", amount100.div(total).alias("pct")).sort("rep").collect()
).toArrow();
console.log("rep\tpct");
for (const row of shares) {
  const rep: unknown = row["rep"];
  const pct: unknown = row["pct"];
  console.log(`${String(rep)}\t${Number(pct).toFixed(1)}`);
}

// A sum with no over() is the grand total beside each row: each row's percent
// of all.
await print(
  await sales
    .select(
      "rep",
      "amount",
      amount100.div(col("amount").sum()).round(0).cast(DataType.Int64).alias("pct_of_all"),
    )
    .sort("rep")
    .collect(),
);
