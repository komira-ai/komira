import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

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

const s = new Session();

// date_diff('day', a, b) is the number of days from a to b, as an integer, and
// order_date + 7 is the date a week on: a date plus a number of days stays a
// date.
const rows = await (await s.sql(
  "SELECT id, date_diff('day', order_date, ship_date) AS days, order_date + 7 AS week_on" +
    " FROM read_csv('orders.csv') ORDER BY id",
)).toArrow();

// A row gives a date as its milliseconds since the Unix epoch (UTC);
// toISOString writes it, and its first ten characters are the date.
console.log("id\tdays\tweek_on");
for (const row of rows) {
  const weekOn = new Date(Number(row["week_on"])).toISOString().slice(0, 10);
  console.log(`${String(row["id"])}\t${String(row["days"])}\t${weekOn}`);
}

// A shifted date column compares with another date column: the orders that
// shipped more than three days after they were placed.
const late = await (await s.sql(
  "SELECT id FROM read_csv('orders.csv') WHERE ship_date > order_date + INTERVAL '3' DAY ORDER BY id",
)).toArrow();
console.log("late");
for (const row of late) {
  console.log(String(row["id"]));
}

s.close();
