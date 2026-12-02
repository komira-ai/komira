import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Bo has no middle initial: an empty field, read as NULL.
writeFileSync("people.csv", "id,first,middle,last\n1,Ana,Q,Diaz\n2,Bo,,Lee\n3,Cy,R,Ito\n");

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

// concat joins the values as they are.
await print(await s.sql(
  "SELECT id, concat(first, ' ', last) AS name FROM read_csv('people.csv') ORDER BY id",
));

// concat_ws puts a separator between the values and skips a missing one.
await print(await s.sql(
  "SELECT id, concat_ws(' ', first, middle, last) AS name FROM read_csv('people.csv') ORDER BY id",
));

// || joins two values and gives NULL when either is NULL: Bo has no middle
// initial, so the whole name is NULL.
await print(await s.sql(
  "SELECT id, first || ' ' || middle || ' ' || last AS name FROM read_csv('people.csv') ORDER BY id",
));

s.close();
