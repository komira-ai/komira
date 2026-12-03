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

writeFileSync("days.csv", "id,d\n1,2026-10-01\n2,2026-10-03\n3,2026-11-15\n4,2026-12-25\n");

// year(), month() and day() read the parts of a date. isodow() counts
// Monday as 1 and Sunday as 7; dayofweek() counts Sunday as 0.
await print(await s.sql(
  "SELECT id, year(d) AS year, month(d) AS month, day(d) AS day," +
    " isodow(d) AS isodow, dayofweek(d) AS dayofweek" +
    " FROM read_csv('days.csv') ORDER BY id",
));

// The weekday as a name: komira's SQL has no dayname() yet, so map the
// isodow number to a name in TypeScript.
const NAMES = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"];
const table = await (await s.sql("SELECT id, isodow(d) AS isodow FROM read_csv('days.csv') ORDER BY id")).toArrow();
console.log("id\tname");
for (const row of table) {
  console.log(`${String(row["id"])}\t${NAMES[Number(row["isodow"]) - 1] ?? "NULL"}`);
}

// The parts are ordinary values: here, the rows that fall on a weekend.
await print(await s.sql("SELECT id FROM read_csv('days.csv') WHERE isodow(d) >= 6 ORDER BY id"));

s.close();
