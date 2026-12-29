import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Sales whose category is spelled several ways. The quotes keep the spaces
// at the ends of the values.
writeFileSync(
  "sales.csv",
  "id,category,amount\n" +
    "1,Books,10\n" +
    '2,"  books",20\n' +
    '3,"BOOKS ",5\n' +
    "4,Toys,7\n" +
    "5,toys,8\n" +
    "6,Tys,3\n" +
    "7,Games,4\n" +
    "8,games,6\n",
);
// A table of known misspellings and what each should become.
writeFileSync("fixes.csv", "raw,clean\ntys,toys\n");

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

// The spellings as they are, each between brackets to show its spaces:
// eight values for three categories.
await print(await s.sql(
  "SELECT concat('[', category, ']') AS category, count(*) AS n" +
    " FROM read_csv('sales.csv') GROUP BY category ORDER BY category",
));

// trim and lower, then map the known misspellings through the lookup
// table: LEFT JOIN keeps every sale, and coalesce keeps the cleaned value
// where the table has no fix for it.
await print(await s.sql(
  "SELECT coalesce(f.clean, c.category) AS category, sum(c.amount) AS total" +
    " FROM (SELECT lower(trim(category)) AS category, amount FROM read_csv('sales.csv')) AS c" +
    " LEFT JOIN read_csv('fixes.csv') AS f ON c.category = f.raw" +
    " GROUP BY 1 ORDER BY 1",
));

// For a few fixes, a CASE does it without a table.
await print(await s.sql(
  "SELECT category, count(*) AS n FROM" +
    " (SELECT CASE WHEN lower(trim(category)) = 'tys' THEN 'toys'" +
    " ELSE lower(trim(category)) END AS category FROM read_csv('sales.csv')) AS cleaned" +
    " GROUP BY category ORDER BY category",
));

s.close();
