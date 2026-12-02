import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Ten order totals; two of them are far from the rest.
const totals = [10, 12, 11, 13, 12, 11, 10, 95, 12, -40];
writeFileSync("orders.csv", "id,total\n" + totals.map((t, i) => `${i + 1},${t}\n`).join(""));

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

// The mean and the population standard deviation, written as
// sqrt(avg(x * x) - avg(x) * avg(x)), as one row to join every row to.
const stats =
  "WITH stats AS (SELECT avg(total) AS mean," +
  " sqrt(avg(total * total) - avg(total) * avg(total)) AS sd FROM read_csv('orders.csv'))";

const s = new Session();

// A z-score rule: flag a value more than 1.5 standard deviations from the
// mean. The z-score is a DOUBLE, which a row gives as a number, and
// toFixed(2) writes it with two decimals.
const flagged = await (await s.sql(
  stats + " SELECT id, total, (total - mean) / sd AS z FROM read_csv('orders.csv'), stats" +
    " WHERE abs(total - mean) > 1.5 * sd ORDER BY id",
)).toArrow();
console.log("id\ttotal\tz");
for (const row of flagged) {
  const id: unknown = row["id"];
  const total: unknown = row["total"];
  const z: unknown = row["z"];
  console.log(`${String(id)}\t${String(total)}\t${Number(z).toFixed(2)}`);
}

// The same rule with a cut-off of 3: no value is that far, so the result
// has its column names and no row.
await print(await s.sql(
  stats + " SELECT id, total FROM read_csv('orders.csv'), stats" +
    " WHERE abs(total - mean) > 3 * sd ORDER BY id",
));

// Each row with its label, from a CASE on the same rule.
await print(await s.sql(
  stats + " SELECT id, total," +
    " CASE WHEN abs(total - mean) > 1.5 * sd THEN 'outlier' ELSE 'ok' END AS label" +
    " FROM read_csv('orders.csv'), stats ORDER BY id",
));

s.close();
