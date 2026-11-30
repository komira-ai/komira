import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A small CSV file. Prices are whole numbers of cents.
writeFileSync("items.csv", "name,price,qty\nana,1050,4\nbo,325,9\ncy,800,16\n");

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

// A function of a column is an expression in SELECT, and the engine runs it
// over every value of the column.
await print(await s.sql(
  "SELECT name, upper(name) AS shout, length(name) AS letters," +
    " replace(name, 'a', '4') AS swapped, price * 2 AS double_price," +
    " abs(qty - 10) AS gap," +
    " CASE WHEN price > 500 THEN 'high' ELSE 'low' END AS band" +
    " FROM read_csv('items.csv') ORDER BY name",
));

// A function of a column can also filter rows, or feed an aggregate.
await print(await s.sql(
  "SELECT name FROM read_csv('items.csv') WHERE length(name) > 2 ORDER BY name",
));
await print(await s.sql(
  "SELECT sum(abs(qty - 10)) AS total_gap, max(length(name)) AS longest" +
    " FROM read_csv('items.csv')",
));

s.close();
