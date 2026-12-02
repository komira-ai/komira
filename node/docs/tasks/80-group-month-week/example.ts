import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Orders with the day each was placed. A column of YYYY-MM-DD values is
// read as a date.
writeFileSync(
  "orders.csv",
  "order_id,order_date,amount\n" +
    "1,2026-09-08,10\n" +
    "2,2026-09-21,20\n" +
    "3,2026-09-24,5\n" +
    "4,2026-10-05,40\n" +
    "5,2026-10-07,15\n" +
    "6,2026-10-31,30\n" +
    "7,2026-11-01,25\n",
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

// date_trunc cuts a date down to the first day of its month, or to the
// Monday that starts its week; GROUP BY it counts each period and ORDER BY
// sorts the periods by date. A row gives a date as its milliseconds since
// the Unix epoch (UTC): toISOString writes it, and its first ten
// characters are the date.
for (const unit of ["month", "week"]) {
  const periods = await (await s.sql(
    `SELECT date_trunc('${unit}', order_date) AS start, count(*) AS n, sum(amount) AS total` +
      " FROM read_csv('orders.csv') GROUP BY 1 ORDER BY start",
  )).toArrow();
  console.log(`${unit}_start\tn\ttotal`);
  for (const row of periods) {
    const start = new Date(Number(row["start"])).toISOString().slice(0, 10);
    console.log(`${start}\t${String(row["n"])}\t${String(row["total"])}`);
  }
}

// The same months with the year and the month as two columns of their own.
await print(await s.sql(
  "SELECT year(order_date) AS year, month(order_date) AS month, count(*) AS n" +
    " FROM read_csv('orders.csv') GROUP BY year(order_date), month(order_date)" +
    " ORDER BY year, month",
));

s.close();
