import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A small CSV file: the last fare is empty, so it reads as NULL.
writeFileSync("trips.csv", "id,city,km,fare\n1,Oslo,3,12.5\n2,Lima,8,20.0\n3,Oslo,5,7.5\n4,Rome,2,30.0\n5,Lima,11,\n");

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

// The row count: count(*) counts the rows. read_csv reads the file in
// the query itself.
await print(await s.sql("SELECT count(*) AS n FROM read_csv('trips.csv')"));

// The first rows: ORDER BY with LIMIT. Without ORDER BY, LIMIT returns
// some rows, not the first ones.
await print(await s.sql("SELECT * FROM read_csv('trips.csv') ORDER BY id LIMIT 2"));

// The columns: LIMIT 0 returns no rows, and the result still names the
// columns of the file.
await print(await s.sql("SELECT * FROM read_csv('trips.csv') LIMIT 0"));

// count(column) counts the values that are not NULL, so it shows the
// missing fare.
await print(await s.sql("SELECT count(*) AS rows_total, count(fare) AS fare_values FROM read_csv('trips.csv')"));

s.close();
