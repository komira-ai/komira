import { writeFileSync } from "node:fs";

import { Session, col, scanCsv } from "@komira-ai/komira";

// Orders with the day each was placed and the day it shipped. A column of
// YYYY-MM-DD values is read as a date.
writeFileSync(
  "orders.csv",
  "id,order_date,ship_date\n" +
    "1,2027-01-30,2027-02-02\n" +
    "2,2028-02-27,2028-03-01\n" +
    "3,2028-03-05,2028-03-05\n" +
    "4,2026-12-30,2027-01-03\n",
);

const DAY_MS = 24 * 60 * 60 * 1000;

const s = new Session();

// A date less a date is a duration, and dt.totalDays() counts its whole days
// as an integer.
const rows = await (
  await scanCsv("orders.csv", { session: s })
    .select(
      "id",
      "order_date",
      col("ship_date").minus(col("order_date")).dt.totalDays().alias("days"),
    )
    .sort("id")
    .collect()
).toArrow();

// A row gives a date as its milliseconds since the Unix epoch (UTC), so a week
// on is 7 days of milliseconds later; toISOString writes it, and its first
// ten characters are the date.
console.log("id\tdays\tweek_on");
for (const row of rows) {
  const weekOn = new Date(Number(row["order_date"]) + 7 * DAY_MS).toISOString().slice(0, 10);
  console.log(`${String(row["id"])}\t${String(row["days"])}\t${weekOn}`);
}

s.close();
