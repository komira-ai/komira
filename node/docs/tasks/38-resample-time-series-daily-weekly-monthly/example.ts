import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

writeFileSync(
  "sales.csv",
  "sold_on,amount\n" +
    "2026-10-01,10.5\n" +
    "2026-10-01,4.5\n" +
    "2026-10-02,20.0\n" +
    "2026-10-05,7.5\n" +
    "2026-10-07,8.5\n" +
    "2026-10-31,4.0\n" +
    "2026-11-02,6.5\n" +
    "2026-11-03,9.5\n",
);

// date_trunc cuts each date down to the start of its day, week (Monday) or
// month; GROUP BY the bucket sums each one. The outer query prints the
// bucket's parts and ORDER BY sorts the buckets by date.
for (const unit of ["day", "week", "month"]) {
  console.log(unit);
  await print(await s.sql(
    "SELECT year(bucket) AS year, month(bucket) AS month, day(bucket) AS day, total, n FROM (" +
      " SELECT bucket, sum(amount) AS total, count(*) AS n FROM (" +
      `  SELECT date_trunc('${unit}', sold_on) AS bucket, amount FROM read_csv('sales.csv')` +
      " ) GROUP BY bucket" +
      ") ORDER BY bucket",
  ));
}

s.close();
