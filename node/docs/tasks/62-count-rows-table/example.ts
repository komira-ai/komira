import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Item 3 has no score: its field is empty, which reads as NULL.
writeFileSync("items.csv", "id,region,score\n1,east,9\n2,west,7\n3,east,\n4,north,5\n5,west,8\n");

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

// count(*) counts rows; count(column) counts the rows where it is not NULL.
await print(await s.sql("SELECT count(*) AS n, count(score) AS scored FROM read_csv('items.csv')"));

// Per group: GROUP BY and count(*), sorted by the key.
await print(await s.sql(
  "SELECT region, count(*) AS n FROM read_csv('items.csv') GROUP BY region ORDER BY region",
));

// The rows that pass a filter: no row passes, and the count is one row, 0.
await print(await s.sql("SELECT count(*) AS n FROM read_csv('items.csv') WHERE score > 100"));

// A result already in hand: its Table's numRows is how many rows it holds.
const east = await (await s.sql("SELECT id FROM read_csv('items.csv') WHERE region = 'east'")).toArrow();
console.log(`east rows: ${east.numRows}`);

s.close();
