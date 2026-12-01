import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A small CSV file: an empty field reads as NULL.
writeFileSync(
  "people.csv",
  "id,name,score,city\n1,Ana,9.5,Oslo\n2,Bo,,Lima\n3,,7.0,\n4,,,Rome\n5,,,\n",
);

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

// Keep the rows with no missing value: test every column with IS NOT NULL.
await print(await s.sql(
  "SELECT id, name, score, city FROM read_csv('people.csv')" +
    " WHERE name IS NOT NULL AND score IS NOT NULL AND city IS NOT NULL" +
    " ORDER BY id",
));

// Test one column only: the rows whose score is present.
await print(await s.sql(
  "SELECT id, name, score, city FROM read_csv('people.csv')" +
    " WHERE score IS NOT NULL ORDER BY id",
));

// OR keeps a row that has a value in at least one of the columns.
await print(await s.sql(
  "SELECT id FROM read_csv('people.csv')" +
    " WHERE name IS NOT NULL OR score IS NOT NULL ORDER BY id",
));

s.close();
