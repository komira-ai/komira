import { writeFileSync } from "node:fs";

import { Session } from "@komira-ai/komira";

writeFileSync("sales.csv", "day_no,sales\n1,10\n2,20\n3,60\n4,40\n5,50\n");

// A row gives a DOUBLE as a number: write it with one decimal, and a null
// as NULL.
function fixed1(v: unknown): string {
  return v == null ? "NULL" : Number(v).toFixed(1);
}

const s = new Session();

// avg over the row and the two before it, in day order: the first rows
// average over the rows there are.
const rolled = await (await s.sql(
  "SELECT day_no, sales," +
    " avg(sales) OVER (ORDER BY day_no ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) AS avg3" +
    " FROM read_csv('sales.csv') ORDER BY day_no",
)).toArrow();
console.log("day_no\tsales\tavg3");
for (const row of rolled) {
  console.log(`${String(row["day_no"])}\t${String(row["sales"])}\t${fixed1(row["avg3"])}`);
}

// NULL until the window is full: count over the same window says how many
// rows the average read, and a CASE with no ELSE is NULL where it is not 3.
const full = await (await s.sql(
  "SELECT day_no," +
    " CASE WHEN count(sales) OVER (ORDER BY day_no ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) = 3" +
    " THEN avg(sales) OVER (ORDER BY day_no ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) END AS avg3" +
    " FROM read_csv('sales.csv') ORDER BY day_no",
)).toArrow();
console.log("day_no\tavg3");
for (const row of full) {
  console.log(`${String(row["day_no"])}\t${fixed1(row["avg3"])}`);
}

s.close();
