import { writeFileSync } from "node:fs";

import { col, scanCsv, type Result } from "@komira-ai/komira";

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
  "products.csv",
  "id,name\n1,Red Widget\n2,blue widget\n3,Gadget (large)\n4,Widget Pro\n5,Gizmo\n",
);
const products = scanCsv("products.csv");

// str.contains with literal true matches the text itself, so ( needs no
// escaping, and it is case-sensitive.
await print(await products.filter(col("name").str.contains("Widget", true)).sort("id").collect());
await print(await products.filter(col("name").str.contains("(large)", true)).sort("id").collect());

// Case-insensitive: lower the text on both sides.
await print(await products.filter(col("name").str.toLowerCase().str.contains("widget", true)).sort("id").collect());

// str.startsWith matches the start of the text.
await print(await products.filter(col("name").str.startsWith("Widget")).sort("id").collect());

// not() keeps the rows that do not match.
await print(await products.filter(col("name").str.contains("Widget", true).not()).sort("id").collect());
