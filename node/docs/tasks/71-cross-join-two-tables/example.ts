import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

writeFileSync("sizes.csv", "size\nS\nM\nL\n");
writeFileSync("colors.csv", "color,code\nred,1\nblue,2\n");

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

// CROSS JOIN pairs every row of one table with every row of the other, and
// takes no ON: 3 sizes and 2 colors give 6 rows.
await print(await s.sql(
  "SELECT s.size AS size, c.color AS color, c.code AS code" +
    " FROM read_csv('sizes.csv') AS s CROSS JOIN read_csv('colors.csv') AS c" +
    " ORDER BY size, color",
));

// A comma between the tables, with no join condition, is the same join.
await print(await s.sql(
  "SELECT count(*) AS n FROM read_csv('sizes.csv') AS s, read_csv('colors.csv') AS c",
));

// When one side is empty, so is the cross join: no color has code 5.
await print(await s.sql(
  "SELECT count(*) AS n FROM read_csv('sizes.csv') AS s" +
    " CROSS JOIN (SELECT color FROM read_csv('colors.csv') WHERE code = 5) AS c",
));

s.close();
