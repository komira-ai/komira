import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Rows 1 and 2 are each written twice.
writeFileSync(
  "people.csv",
  "id,name,city\n1,Ana,Oslo\n2,Bo,Rome\n1,Ana,Oslo\n3,Cy,Oslo\n2,Bo,Rome\n4,Ana,Lima\n",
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

// DISTINCT drops the rows that are equal on every column.
await print(await s.sql(
  "SELECT DISTINCT id, name, city FROM read_csv('people.csv') ORDER BY id",
));

// One row per name: DISTINCT ON keeps the first row of each name under the
// query's ORDER BY, here the highest id.
await print(await s.sql(
  "SELECT DISTINCT ON (name) id, name, city FROM read_csv('people.csv')" +
    " ORDER BY name, id DESC",
));

// Or number the rows of each name and keep number 1 with QUALIFY, a filter
// over a window function's result. ORDER BY in the window chooses which
// row of a name is kept.
await print(await s.sql(
  "SELECT id, name, city FROM read_csv('people.csv')" +
    " QUALIFY row_number() OVER (PARTITION BY name ORDER BY id) = 1 ORDER BY id",
));

// Keep only the rows that no other row equals: group on every column and
// keep the groups of one row.
await print(await s.sql(
  "SELECT id, name, city FROM read_csv('people.csv')" +
    " GROUP BY id, name, city HAVING count(*) = 1 ORDER BY id",
));

// How many rows are left once the copies are dropped.
await print(await s.sql(
  "SELECT count(*) AS rows_kept FROM" +
    " (SELECT DISTINCT id, name, city FROM read_csv('people.csv')) d",
));

// Only the names: select the column first.
await print(await s.sql(
  "SELECT DISTINCT name FROM read_csv('people.csv') ORDER BY name",
));

s.close();
