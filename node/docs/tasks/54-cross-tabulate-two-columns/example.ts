import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// One row per ticket. No api ticket is high, and no data ticket is low.
writeFileSync("tickets.csv", "team,priority\nweb,high\nweb,low\nweb,high\napi,low\napi,low\ndata,high\n");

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

// PIVOT with count: one row per team, one column per listed priority. A pair
// that never occurs counts 0.
await print(await s.sql(
  "SELECT * FROM read_csv('tickets.csv') PIVOT (count(*) FOR priority IN ('high', 'low'))" +
    " ORDER BY team",
));

// The same table by hand, one count(CASE WHEN ...) per column, with each
// team's total beside it.
await print(await s.sql(
  "SELECT team," +
    " count(CASE WHEN priority = 'high' THEN 1 END) AS high," +
    " count(CASE WHEN priority = 'low' THEN 1 END) AS low," +
    " count(*) AS total" +
    " FROM read_csv('tickets.csv') GROUP BY team ORDER BY team",
));

// The long form: one row per pair that occurs.
await print(await s.sql(
  "SELECT team, priority, count(*) AS n FROM read_csv('tickets.csv')" +
    " GROUP BY team, priority ORDER BY team, priority",
));

s.close();
