import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Names with spaces at their ends, mixed case and a hyphen. The quotes keep
// the spaces in the values.
writeFileSync("people.csv", 'id,name\n1,"  Ana SMITH "\n2,bo-JONES\n3," cy   LEE"\n');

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

// lower, trim and replace compose as functions: trim takes the spaces off
// both ends, lower the case, and replace turns each '-' into a space.
await print(await s.sql(
  "SELECT id, replace(lower(trim(name)), '-', ' ') AS name" +
    " FROM read_csv('people.csv') ORDER BY id",
));

// trim leaves the spaces inside a value: the lengths before and after.
await print(await s.sql(
  "SELECT id, length(name) AS before, length(trim(name)) AS after" +
    " FROM read_csv('people.csv') ORDER BY id",
));

s.close();
