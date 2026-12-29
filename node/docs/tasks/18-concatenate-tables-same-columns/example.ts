import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// Two small CSV files with the same columns. An empty field reads as NULL.
writeFileSync("jan.csv", "id,name,amt\n1,Ana,9\n2,Bo,7\n");
writeFileSync("feb.csv", "id,name,amt\n3,Cy,4\n4,Di,\n");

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

// UNION ALL stacks the rows of one query after the rows of the other. The
// columns match by position, so each SELECT lists them in the same order.
await print(await s.sql(
  "SELECT id, name, amt FROM read_csv('jan.csv')" +
    " UNION ALL SELECT id, name, amt FROM read_csv('feb.csv') ORDER BY id",
));

// Tag each row with the table it came from.
await print(await s.sql(
  "SELECT 'jan' AS month, id, name, amt FROM read_csv('jan.csv')" +
    " UNION ALL SELECT 'feb', id, name, amt FROM read_csv('feb.csv') ORDER BY id",
));

// UNION ALL keeps every row, UNION drops the rows that repeat. Here a file
// is stacked on itself.
await print(await s.sql(
  "SELECT count(*) AS union_all_rows FROM (" +
    "SELECT id, name, amt FROM read_csv('jan.csv')" +
    " UNION ALL SELECT id, name, amt FROM read_csv('jan.csv')) AS t",
));
await print(await s.sql(
  "SELECT count(*) AS union_rows FROM (" +
    "SELECT id, name, amt FROM read_csv('jan.csv')" +
    " UNION SELECT id, name, amt FROM read_csv('jan.csv')) AS t",
));

s.close();
