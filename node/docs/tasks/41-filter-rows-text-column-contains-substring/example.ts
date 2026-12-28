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
  "products.csv",
  "id,name\n1,Red Widget\n2,blue widget\n3,Gadget (large)\n4,Widget Pro\n5,Gizmo\n",
);

// LIKE matches a pattern, where % is any text; it is case-sensitive.
await print(await s.sql("SELECT id, name FROM read_csv('products.csv') WHERE name LIKE '%Widget%' ORDER BY id"));

// contains() matches the text itself, so ( needs no escaping.
await print(await s.sql("SELECT id, name FROM read_csv('products.csv') WHERE contains(name, '(large)') ORDER BY id"));

// Case-insensitive: ILIKE.
await print(await s.sql("SELECT id, name FROM read_csv('products.csv') WHERE name ILIKE '%widget%' ORDER BY id"));

// starts_with() matches the start of the text.
await print(await s.sql("SELECT id, name FROM read_csv('products.csv') WHERE starts_with(name, 'Widget') ORDER BY id"));

// NOT LIKE keeps the rows that do not match.
await print(await s.sql("SELECT id, name FROM read_csv('products.csv') WHERE name NOT LIKE '%Widget%' ORDER BY id"));

s.close();
