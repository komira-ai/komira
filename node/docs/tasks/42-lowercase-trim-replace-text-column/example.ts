import { writeFileSync } from "node:fs";

import { col, scanCsv, type Result } from "@komira-ai/komira";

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

const people = scanCsv("people.csv");

// toLowerCase, stripChars and replaceAll compose as calls on the column:
// stripChars takes the spaces off both ends, toLowerCase the case, and
// replaceAll turns each "-" into a space.
await print(
  await people
    .sort("id")
    .select("id", col("name").str.stripChars().str.toLowerCase().str.replaceAll("-", " ", true).alias("name"))
    .collect(),
);

// stripChars leaves the spaces inside a value: the lengths before and after.
await print(
  await people
    .sort("id")
    .select("id", col("name").str.lenChars().alias("before"), col("name").str.stripChars().str.lenChars().alias("after"))
    .collect(),
);
