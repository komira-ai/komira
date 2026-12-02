import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

const s = new Session();

// Name the delimiter in the query: read_csv takes it as delim.
await print(await s.sql("SELECT * FROM read_csv('orders.psv', delim = '|') ORDER BY id"));
await print(await s.sql("SELECT * FROM read_csv('orders_eu.csv', delim = ';') ORDER BY id"));

// No header line: header = false reads every line as a row, and the columns
// are named column0, column1, ... as DuckDB names them.
writeFileSync("scores.csv", '1,Ana,3\n2,"Bo, Jr.",5\n');
await print(await s.sql("SELECT * FROM read_csv('scores.csv', header = false) ORDER BY column0"));

// Lines above the header: skip = 1 drops the note on the first line, and the
// next line holds the column names.
writeFileSync("notes.csv", "exported by the till\nid,name\n1,Ana\n2,Bo\n");
await print(await s.sql("SELECT * FROM read_csv('notes.csv', skip = 1) ORDER BY id"));

s.close();
