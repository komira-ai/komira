import { writeFileSync } from "node:fs";

import { scanCsv, type Result } from "@komira-ai/komira";

// A pipe-separated file and a semicolon-separated one, each with a header line.
writeFileSync("orders.psv", "id|name|qty\n1|Ana|3\n2|Bo|5\n");
writeFileSync("orders_eu.csv", "id;name;qty\n3;Cy;7\n4;Di;2\n");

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

// Name the delimiter: scanCsv takes it as sep.
await print(await scanCsv("orders.psv", { sep: "|" }).sort("id").collect());
await print(await scanCsv("orders_eu.csv", { sep: ";" }).sort("id").collect());

// No header line: hasHeader: false reads every line as a row, and the columns
// are named column0, column1, ...
writeFileSync("scores.csv", '1,Ana,3\n2,"Bo, Jr.",5\n');
await print(await scanCsv("scores.csv", { hasHeader: false }).sort("column0").collect());
