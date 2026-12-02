import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// One row per name and quarter. Bo has no q2 and Cy no q3, and Cy has two q2
// rows.
writeFileSync(
  "scores.csv",
  "name,quarter,score\nAna,q1,10\nAna,q2,20\nAna,q3,30\nBo,q1,5\nBo,q3,7\nCy,q1,1\nCy,q2,2\nCy,q2,4\n",
);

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

// PIVOT: one column per listed quarter, one row per name. A name with no row
// for a quarter gets NULL; max keeps the larger of Cy's two q2 scores.
await print(await s.sql(
  "SELECT * FROM read_csv('scores.csv') PIVOT (max(score) FOR quarter IN ('q1', 'q2', 'q3'))" +
    " ORDER BY name",
));

// sum adds Cy's two q2 scores. q4, listed but in no row, is a column of NULLs.
await print(await s.sql(
  "SELECT * FROM read_csv('scores.csv') PIVOT (sum(score) FOR quarter IN ('q1', 'q2', 'q3', 'q4'))" +
    " ORDER BY name",
));

// The same table by hand: one aggregate over CASE WHEN per new column,
// grouped by the row key.
await print(await s.sql(
  "SELECT name," +
    " max(CASE WHEN quarter = 'q1' THEN score END) AS q1," +
    " max(CASE WHEN quarter = 'q2' THEN score END) AS q2," +
    " max(CASE WHEN quarter = 'q3' THEN score END) AS q3" +
    " FROM read_csv('scores.csv') GROUP BY name ORDER BY name",
));

s.close();
