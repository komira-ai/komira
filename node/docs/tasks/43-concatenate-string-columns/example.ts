import { writeFileSync } from "node:fs";

import { concatString, scanCsv, type Result } from "@komira-ai/komira";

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

const people = scanCsv("people.csv");

// concatString joins the columns with the separator between them: a first and
// a last name.
await print(await people.select("id", concatString(["first", "last"], " ").alias("name")).sort("id").collect());

// With three columns, a missing value is left out together with its
// separator.
await print(await people.select("id", concatString(["first", "middle", "last"], " ").alias("name")).sort("id").collect());
