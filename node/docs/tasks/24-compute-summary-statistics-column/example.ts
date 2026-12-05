import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A column with a missing value (an empty cell): the statistics skip it.
writeFileSync("prices.csv", "item,price\na,10\nb,20\nc,20\nd,30\ne,51\nf,\n");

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

// One row of aggregates over the column.
await print(await s.sql(
  "SELECT count(*) AS rows, count(price) AS n, count(DISTINCT price) AS distinct_n," +
    " min(price) AS lo, max(price) AS hi, sum(price) AS total, avg(price) AS mean" +
    " FROM read_csv('prices.csv')",
));

// The median and the quartiles, and the sample standard deviation and
// variance. Each is a double, which toFixed(2) writes with two decimals.
const spread = await (await s.sql(
  "SELECT median(price) AS median, quantile_cont(price, 0.25) AS q1, quantile_cont(price, 0.75) AS q3," +
    " stddev_samp(price) AS sd, var_samp(price) AS var FROM read_csv('prices.csv')",
)).toArrow();
const spreadNames = spread.schema.fields.map((f) => f.name);
console.log(spreadNames.join("\t"));
for (const row of spread) {
  console.log(spreadNames.map((n) => { const v: unknown = row[n]; return Number(v).toFixed(2); }).join("\t"));
}

s.close();
