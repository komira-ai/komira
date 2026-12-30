import { writeFileSync } from "node:fs";

import { col, len, scanCsv, type Result } from "@komira-ai/komira";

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

const trips = scanCsv("trips.csv");

// The row count: len() counts the rows.
await print(await trips.select(len().alias("n")).collect());

// The first rows: sort, then head. Without the sort, head returns some
// rows, not the first ones.
await print(await trips.sort("id").head(2).collect());

// The columns: head(0) returns no rows, and the result still names the
// columns of the file.
await print(await trips.head(0).collect());

// count() on a column counts the values that are not NULL, so it shows the
// missing fare.
await print(await trips.select(
  len().alias("rows_total"),
  col("fare").count().alias("fare_values"),
).collect());
