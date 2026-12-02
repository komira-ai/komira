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

writeFileSync(
  "contacts.csv",
  "id,contact\n1,ana@shop.example\n2,bo@mail.example\n3,no email\n4,cy@shop.example\n",
);

// regexp_extract(text, pattern, group) returns the text of one capture group,
// and an empty string where the pattern does not match (row 3).
await print(await s.sql(
  "SELECT id," +
    " regexp_extract(contact, '^([a-z]+)@', 1) AS name," +
    " regexp_extract(contact, '@([a-z.]+)', 1) AS domain," +
    " contact" +
    " FROM read_csv('contacts.csv') ORDER BY id",
));

// Group 0 is the whole match. regexp_matches keeps the rows that match.
await print(await s.sql(
  "SELECT id, regexp_extract(contact, '[a-z]+@shop', 0) AS matched" +
    " FROM read_csv('contacts.csv') WHERE regexp_matches(contact, '@shop[.]') ORDER BY id",
));

s.close();
