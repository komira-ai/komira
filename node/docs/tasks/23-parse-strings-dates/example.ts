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

// ISO text (YYYY-MM-DD) is read as a date by read_csv itself.
writeFileSync("orders.csv", "id,shipped\n1,2026-09-15\n2,2026-10-01\n3,2026-12-31\n");
const types = await (await s.sql("SELECT shipped FROM read_csv('orders.csv')")).toArrow();
console.log(String(types.schema.fields[0]?.type));
await print(await s.sql(
  "SELECT id, year(shipped) AS year, month(shipped) AS month, day(shipped) AS day," +
    " date_diff('day', DATE '2026-09-01', shipped) AS days" +
    " FROM read_csv('orders.csv') WHERE shipped >= DATE '2026-10-01' ORDER BY id",
));

// Any other format: parse the text in TypeScript, write it in ISO form, and
// read_csv reads it as a date. A value that does not match throws here,
// before komira sees it.
const us = ["09/15/2026", "10/20/2026", "12/31/2026"];
const iso = us.map((text) => {
  const m = /^(\d{2})\/(\d{2})\/(\d{4})$/.exec(text);
  if (m === null) {
    throw new RangeError(`not MM/DD/YYYY: ${text}`);
  }
  return `${m[3]}-${m[1]}-${m[2]}`;
});
writeFileSync("us_orders.csv", "id,shipped\n" + iso.map((d, i) => `${i + 1},${d}\n`).join(""));
await print(await s.sql(
  "SELECT id, year(shipped) AS year, month(shipped) AS month, day(shipped) AS day" +
    " FROM read_csv('us_orders.csv') WHERE shipped < DATE '2026-12-01' ORDER BY id",
));

s.close();
