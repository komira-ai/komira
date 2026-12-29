import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// One row per name, one column per quarter. Bo has no q2 score: the field is
// empty, which read_csv reads as NULL.
writeFileSync("scores.csv", "name,q1,q2,q3\nAna,10,20,30\nBo,5,,7\nCy,1,2,3\n");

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

// UNPIVOT: one row per name and listed column. The column's name goes into
// quarter and its value into score; a NULL score gives no row.
await print(await s.sql(
  "SELECT * FROM read_csv('scores.csv') UNPIVOT (score FOR quarter IN (q1, q2, q3))" +
    " ORDER BY name, quarter",
));

// INCLUDE NULLS keeps Bo's missing q2 as a row with a NULL score.
await print(await s.sql(
  "SELECT * FROM read_csv('scores.csv') UNPIVOT INCLUDE NULLS (score FOR quarter IN (q1, q2, q3))" +
    " ORDER BY name, quarter",
));

// AS gives a column's row its own label, and a column not listed (q3) stays
// a column, repeated on each of its name's rows.
await print(await s.sql(
  "SELECT * FROM read_csv('scores.csv') UNPIVOT (score FOR quarter IN (q1 AS 'first', q2 AS 'second'))" +
    " ORDER BY name, quarter",
));

// The same rows by hand: one SELECT per column, stacked with UNION ALL, which
// keeps the NULL score.
await print(await s.sql(
  "SELECT name, 'q1' AS quarter, q1 AS score FROM read_csv('scores.csv')" +
    " UNION ALL SELECT name, 'q2', q2 FROM read_csv('scores.csv')" +
    " UNION ALL SELECT name, 'q3', q3 FROM read_csv('scores.csv')" +
    " ORDER BY name, quarter",
));

s.close();
