import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// count and level hold text that is not a number, and sensor d has empty
// fields.
writeFileSync("readings.csv", "sensor,count,level\na,12,12.5\nb,oops,n/a\nc,7,7\nd,,\ne,3,3.25\n");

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

// The columns read as text.
await print(await s.sql("SELECT sensor, count, level FROM read_csv('readings.csv') ORDER BY sensor"));

// Keep a value only where it reads as a number, an empty field where it
// does not, and write the result to a new file.
await s.sql(
  "COPY (SELECT sensor," +
    " CASE WHEN regexp_full_match(count, '[+-]?[0-9]+') THEN count ELSE '' END AS count," +
    " CASE WHEN regexp_full_match(level, '[+-]?[0-9]+(\\.[0-9]+)?') THEN level ELSE '' END AS level" +
    " FROM read_csv('readings.csv')) TO 'numbers.csv' (FORMAT csv, HEADER true)",
);

// The new file reads count as integers and level as doubles, NULL in the
// empty fields.
await print(await s.sql("SELECT sensor, count, level FROM read_csv('numbers.csv') ORDER BY sensor"));

// The converted columns are numbers, so they aggregate: NULLs are skipped.
// The mean, a double, is written with two decimals.
const totals = await (await s.sql(
  "SELECT sum(count) AS count_sum, avg(level) AS level_mean FROM read_csv('numbers.csv')",
)).toArrow();
for (const row of totals) {
  const sum: unknown = row["count_sum"];
  const mean: unknown = row["level_mean"];
  console.log(`${String(sum)} ${Number(mean).toFixed(2)}`);
}

s.close();
