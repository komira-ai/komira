import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync("readings.csv", "id,reading\n1,5\n2,10\n3,19\n4,25\n5,40\n");
writeFileSync("bands.csv", "band,lo,hi\nlow,0,9\nmid,10,19\nhigh,20,29\n");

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

// A range join: ON takes a condition between the two tables, not only
// an equality. BETWEEN includes both bounds. read_csv reads each file in
// the query itself.
await print(await s.sql(
  "SELECT r.id AS id, r.reading AS reading, b.band AS band" +
    " FROM read_csv('readings.csv') AS r JOIN read_csv('bands.csv') AS b" +
    " ON r.reading BETWEEN b.lo AND b.hi ORDER BY r.id",
));

// The same join with two comparisons: here the upper bound is excluded.
await print(await s.sql(
  "SELECT r.id AS id, b.band AS band" +
    " FROM read_csv('readings.csv') AS r JOIN read_csv('bands.csv') AS b" +
    " ON r.reading >= b.lo AND r.reading < b.hi ORDER BY r.id",
));

s.close();
