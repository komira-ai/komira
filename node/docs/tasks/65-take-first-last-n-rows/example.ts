import { writeFileSync } from "node:fs";

import { scanCsv, type Result } from "@komira-ai/komira";

writeFileSync("scores.csv", "id,name,score\n1,Ana,72\n2,Bo,95\n3,Cy,60\n4,Di,88\n5,Ed,79\n6,Flo,91\n");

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

const scores = scanCsv("scores.csv");

// The first N: sort, then head(N). Here the three best scores.
await print(await scores.sort("score", true).head(3).collect());

// The last N: sort the other way, then head(N); they come out last first.
await print(await scores.sort("id", true).head(2).collect());

// The last N in their own order: sort them back.
await print(await scores.sort("id", true).head(2).sort("id").collect());

// A Table already in hand: slice(begin, end) keeps the rows from begin up to
// end by position, and slice(begin) the rows from begin to the last.
const table = await (await scores.sort("id").select("id", "name").collect()).toArrow();
for (const row of table.slice(0, 2)) {
  console.log(`head ${String(row["id"])} ${String(row["name"])}`);
}
for (const row of table.slice(table.numRows - 2)) {
  console.log(`tail ${String(row["id"])} ${String(row["name"])}`);
}

// A slice past the end keeps the rows there are.
console.log(`slice(0, 100): ${table.slice(0, 100).numRows} rows`);
