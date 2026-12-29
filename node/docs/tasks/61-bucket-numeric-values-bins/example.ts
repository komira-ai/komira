import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync("scores.csv", "id,score\n1,95\n2,72\n3,58\n4,88\n5,41\n6,79\n7,100\n");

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

// CASE WHEN gives each range a label. It takes the first branch that holds,
// so the highest range comes first.
await print(await s.sql(
  "SELECT id, CASE WHEN score >= 90 THEN 'A' WHEN score >= 70 THEN 'B' ELSE 'C' END AS grade" +
    " FROM read_csv('scores.csv') ORDER BY id",
));

// Bins of equal width, here 20: score minus its remainder is the bin's start.
await print(await s.sql(
  "SELECT lo, count(*) AS n FROM (SELECT score - score % 20 AS lo FROM read_csv('scores.csv')) AS b" +
    " GROUP BY lo ORDER BY lo",
));

s.close();
