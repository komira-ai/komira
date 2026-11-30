import { readFileSync, writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A small CSV file: an empty cell reads as NULL.
writeFileSync("sales.csv", "id,region,qty,amount\n1,north,2,25\n2,south,5,\n3,north,3,45\n4,east,1,10\n");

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

// COPY writes a query's rows to a CSV file and answers how many it wrote.
await print(await s.sql(
  "COPY (SELECT id, region, amount FROM read_csv('sales.csv')" +
    " WHERE region <> 'east' ORDER BY id)" +
    " TO 'out.csv' (FORMAT csv, HEADER true)",
));
process.stdout.write(readFileSync("out.csv", "utf8"));

// Any query can be written: here the totals of each region.
await print(await s.sql(
  "COPY (SELECT region, sum(qty) AS qty FROM read_csv('sales.csv')" +
    " GROUP BY region ORDER BY region)" +
    " TO 'totals.csv' (FORMAT csv, HEADER true)",
));
process.stdout.write(readFileSync("totals.csv", "utf8"));

s.close();
