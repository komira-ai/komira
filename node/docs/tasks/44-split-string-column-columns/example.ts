import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Cy has one name only.
writeFileSync("people.csv", "id,full_name\n1,Ana Smith\n2,Bo Lee\n3,Cy\n");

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

// One regexp_extract per part, each taking one capture group of the same
// pattern, beside the name they come from. A part the string lacks is '',
// printed as nothing.
await print(await s.sql(
  "SELECT id," +
    " regexp_extract(full_name, '^(\\S+) ?(.*)$', 1) AS first," +
    " regexp_extract(full_name, '^(\\S+) ?(.*)$', 2) AS last, full_name" +
    " FROM read_csv('people.csv') ORDER BY id",
));

s.close();
