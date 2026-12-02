import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

const s = new Session();

// SUM(amount) OVER (PARTITION BY region) is each row's group total, beside
// the row, and the division reads it in the same SELECT. round() gives a
// whole percent, a DOUBLE, which the cast makes an integer.
await print(await s.sql(
  "SELECT region, rep, amount, SUM(amount) OVER (PARTITION BY region) AS total," +
    " CAST(round(amount * 100.0 / SUM(amount) OVER (PARTITION BY region)) AS BIGINT) AS pct" +
    " FROM read_csv('sales.csv') ORDER BY region, rep",
));

// The percent rounded to one decimal by round(x, 1), a DOUBLE: a row gives
// it as a number, and toFixed(1) writes it with its one decimal.
const shares = await (await s.sql(
  "SELECT rep, round(amount * 100.0 / SUM(amount) OVER (PARTITION BY region), 1) AS pct" +
    " FROM read_csv('sales.csv') ORDER BY rep",
)).toArrow();
console.log("rep\tpct");
for (const row of shares) {
  const rep: unknown = row["rep"];
  const pct: unknown = row["pct"];
  console.log(`${String(rep)}\t${Number(pct).toFixed(1)}`);
}

// OVER () with no partition is the grand total: each row's percent of all.
await print(await s.sql(
  "SELECT rep, amount, CAST(round(amount * 100.0 / SUM(amount) OVER ()) AS BIGINT) AS pct_of_all" +
    " FROM read_csv('sales.csv') ORDER BY rep",
));

s.close();
