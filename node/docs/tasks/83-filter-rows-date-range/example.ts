import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

// An ISO date (YYYY-MM-DD) column is read as a date.
writeFileSync(
  "orders.csv",
  "id,item,order_date\n" +
    "1,pen,2026-09-01\n" +
    "2,ink,2026-09-03\n" +
    "3,pad,2026-09-05\n" +
    "4,pen,2026-09-07\n" +
    "5,cap,2026-09-10\n" +
    "6,ink,2026-09-12\n",
);

const s = new Session();

// Runs a query over orders.csv with the condition `where` and prints the
// condition, then the id, item and order_date of each row. A row gives a
// date as its milliseconds since the Unix epoch (UTC): toISOString writes
// it, and its first ten characters are the date.
async function filter(where: string): Promise<void> {
  const rows = await (await s.sql(
    `SELECT id, item, order_date FROM read_csv('orders.csv') WHERE ${where} ORDER BY id`,
  )).toArrow();
  console.log(where);
  console.log("id\titem\torder_date");
  for (const row of rows) {
    const day = new Date(Number(row["order_date"])).toISOString().slice(0, 10);
    console.log(`${String(row["id"])}\t${String(row["item"])}\t${day}`);
  }
}

// BETWEEN keeps both ends.
await filter("order_date BETWEEN DATE '2026-09-03' AND DATE '2026-09-07'");

// Half-open: from a date up to, not including, seven days later.
await filter("order_date >= DATE '2026-09-05' AND order_date < DATE '2026-09-05' + INTERVAL '7' DAY");

// A range that holds no date answers no row.
await filter("order_date BETWEEN DATE '2026-10-01' AND DATE '2026-10-31'");

s.close();
