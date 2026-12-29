import { writeFileSync } from "node:fs";

import { col, len, scanCsv, type Result } from "@komira-ai/komira";

writeFileSync(
  "visits.csv",
  "visit_id,city\n1,Oslo\n2,Lima\n3,Oslo\n4,Pune\n5,Lima\n6,Oslo\n7,Rome\n",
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

const visits = scanCsv("visits.csv");

// groupBy the column, count the rows. Pune and Rome both appear once, so the
// city is a second sort key and the order is fixed.
await print(
  await visits
    .groupBy("city")
    .agg(len().alias("n"))
    .sort(["n", "city"], { descending: [true, false] })
    .collect(),
);

// len() counts every row, and nUnique the distinct values of a column.
await print(await visits.select(len().alias("visits"), col("city").nUnique().alias("cities")).collect());
