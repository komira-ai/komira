import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A small CSV file to read: an empty field reads as NULL.
writeFileSync("people.csv", "id,name,city,score\n1,Ana,Oslo,9.5\n2,Bo,Lima,7.0\n3,Cy,Oslo,\n");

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

// read_csv reads the file in the query: the column names come from the
// header line and the types from the rows.
await print(await s.sql("SELECT * FROM read_csv('people.csv') ORDER BY id"));

// The Arrow type of each column.
const people = await (await s.sql("SELECT * FROM read_csv('people.csv')")).toArrow();
console.log(people.schema.fields.map((f) => `${f.name} ${String(f.type)}`).join("\t"));

// Another delimiter: one ASCII character between fields, named by delim.
writeFileSync("people.tsv", "id\tname\n1\tAna\n2\tBo\n");
await print(await s.sql("SELECT * FROM read_csv('people.tsv', delim = '\t') ORDER BY id"));

s.close();
