import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Rows 7 and 8 have no email: an empty field reads as NULL.
writeFileSync(
  "people.csv",
  "id,name,email\n" +
    "1,Ana,ana@example.com\n" +
    "2,Bo,bo@example.com\n" +
    "3,Ana B,ana@example.com\n" +
    "4,Cy,cy@example.com\n" +
    "5,Bo,bo@example.com\n" +
    "6,Bo,bo@example.com\n" +
    "7,Di,\n" +
    "8,Ed,\n",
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

// Group by the columns that define a duplicate and keep the groups seen
// twice or more. The rows with no email form one group of their own.
await print(await s.sql(
  "SELECT email, count(*) AS n FROM read_csv('people.csv')" +
    " GROUP BY email HAVING count(*) > 1 ORDER BY email",
));

// The key is every column named: name and email together find only Bo.
await print(await s.sql(
  "SELECT name, email, count(*) AS n FROM read_csv('people.csv')" +
    " GROUP BY name, email HAVING count(*) > 1 ORDER BY name, email",
));

// A window count keeps every row of each duplicated group, whole. The
// WHERE leaves out the rows with no email.
await print(await s.sql(
  "SELECT id, name, email FROM" +
    " (SELECT id, name, email, count(*) OVER (PARTITION BY email) AS n" +
    " FROM read_csv('people.csv') WHERE email IS NOT NULL) AS counted" +
    " WHERE n > 1 ORDER BY id",
));

// Only the extra copies: number the rows of each group and keep the later
// ones, so the first row of a group is not reported.
await print(await s.sql(
  "SELECT id, name, email FROM" +
    " (SELECT id, name, email, row_number() OVER (PARTITION BY name, email ORDER BY id) AS rn" +
    " FROM read_csv('people.csv')) AS numbered" +
    " WHERE rn > 1 ORDER BY id",
));

s.close();
