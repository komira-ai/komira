import { writeFileSync } from "node:fs";

import { scanCsv, type Result } from "@komira-ai/komira";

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

// scanCsv names the file and reads it when the frame is collected: the column
// names come from the header line and the types from the rows.
const people = scanCsv("people.csv");
await print(await people.sort("id").collect());

// The Arrow type of each column.
const typed = await (await people.collect()).toArrow();
console.log(typed.schema.fields.map((f) => `${f.name} ${String(f.type)}`).join("\t"));

// Another delimiter: one ASCII character between fields, named by sep.
writeFileSync("people.tsv", "id\tname\n1\tAna\n2\tBo\n");
await print(await scanCsv("people.tsv", { sep: "\t" }).sort("id").collect());
