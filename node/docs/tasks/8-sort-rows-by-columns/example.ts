import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Cy has no score: the empty field reads as NULL.
writeFileSync("scores.csv", "name,team,score\nAna,red,9\nBo,blue,7\nCy,red,\nDi,blue,9\nEd,red,7\nFlo,blue,5\n");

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

// ORDER BY lists the keys, each with its own direction. A NULL sorts last
// in both directions unless the key says NULLS FIRST.
await print(await s.sql(
  "SELECT name, team, score FROM read_csv('scores.csv')" +
    " ORDER BY team, score DESC",
));

// NULLS FIRST moves the NULL score to the front; name breaks the tie
// between rows with the same score.
await print(await s.sql(
  "SELECT name, score FROM read_csv('scores.csv')" +
    " ORDER BY score DESC NULLS FIRST, name",
));

// Directions mix freely: team downwards, then score upwards, then name.
await print(await s.sql(
  "SELECT name, team, score FROM read_csv('scores.csv')" +
    " ORDER BY team DESC, score, name",
));

s.close();
