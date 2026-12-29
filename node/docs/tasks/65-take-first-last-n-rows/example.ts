import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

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

const s = new Session();

// The first N: sort, then LIMIT N. Here the three best scores.
await print(await s.sql("SELECT * FROM read_csv('scores.csv') ORDER BY score DESC LIMIT 3"));

// The last N: sort the other way, then LIMIT N; they come out last first.
await print(await s.sql("SELECT * FROM read_csv('scores.csv') ORDER BY id DESC LIMIT 2"));

// The last N in their own order: the same query as a subquery, sorted back.
await print(await s.sql(
  "SELECT * FROM (SELECT * FROM read_csv('scores.csv') ORDER BY id DESC LIMIT 2) ORDER BY id",
));

// A Table already in hand: slice(begin, end) keeps the rows from begin up to
// end by position, and slice(begin) the rows from begin to the last.
const table = await (await s.sql("SELECT id, name FROM read_csv('scores.csv') ORDER BY id")).toArrow();
for (const row of table.slice(0, 2)) {
  console.log(`head ${String(row["id"])} ${String(row["name"])}`);
}
for (const row of table.slice(table.numRows - 2)) {
  console.log(`tail ${String(row["id"])} ${String(row["name"])}`);
}

// A slice past the end keeps the rows there are.
console.log(`slice(0, 100): ${table.slice(0, 100).numRows} rows`);

s.close();
