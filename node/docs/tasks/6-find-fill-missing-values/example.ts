import { writeFileSync } from "node:fs";

import { Session, type Result } from "@komira-ai/komira";

// A small CSV file: an empty field reads as NULL.
writeFileSync("readings.csv", "id,city,score,qty\n1,Oslo,12.5,3\n2,,8.0,\n3,Lima,,\n4,Rome,,\n");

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

// IS NULL finds the rows with a missing value.
await print(await s.sql(
  "SELECT id FROM read_csv('readings.csv') WHERE score IS NULL ORDER BY id",
));

// count(*) less count(column) counts the missing values of each column.
await print(await s.sql(
  "SELECT count(*) - count(city) AS city_missing," +
    " count(*) - count(score) AS score_missing," +
    " count(*) - count(qty) AS qty_missing FROM read_csv('readings.csv')",
));

// COALESCE puts a value where one is missing.
await print(await s.sql(
  "SELECT id, COALESCE(city, 'unknown') AS city," +
    " COALESCE(score, 0) AS score, COALESCE(qty, 0) AS qty" +
    " FROM read_csv('readings.csv') ORDER BY id",
));

// A column that says whether a value is present.
await print(await s.sql(
  "SELECT id, CASE WHEN score IS NULL THEN 'no' ELSE 'yes' END AS has_score" +
    " FROM read_csv('readings.csv') ORDER BY id",
));

s.close();
