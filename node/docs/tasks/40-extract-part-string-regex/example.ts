import { writeFileSync } from "node:fs";

import { col, lit, scanCsv, type Result } from "@komira-ai/komira";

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

writeFileSync(
  "contacts.csv",
  "id,contact\n1,ana@shop.example\n2,bo@mail.example\n3,no email\n4,cy@shop.example\n",
);

const contacts = scanCsv("contacts.csv");

// str.extract(pattern, group) returns the text of one capture group, and null
// where the pattern does not match (row 3); fillNull turns that into an empty
// string.
await print(await contacts.select(
  "id",
  col("contact").str.extract("^([a-z]+)@", 1).fillNull(lit("")).alias("name"),
  col("contact").str.extract("@([a-z.]+)", 1).fillNull(lit("")).alias("domain"),
  "contact",
).sort("id").collect());

// Group 0 is the whole match. str.contains keeps the rows that match.
await print(await contacts
  .filter(col("contact").str.contains("@shop[.]"))
  .select("id", col("contact").str.extract("[a-z]+@shop", 0).alias("matched"))
  .sort("id")
  .collect());
