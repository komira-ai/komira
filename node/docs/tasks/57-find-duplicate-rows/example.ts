import { writeFileSync } from "node:fs";

import { col, len, scanCsv, type Result } from "@komira-ai/komira";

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

const people = scanCsv("people.csv");

// Group by the columns that define a duplicate and keep the groups seen
// twice or more. The rows with no email form one group of their own, which
// sorts last because nullsLast is true.
await print(
  await people
    .groupBy("email")
    .agg(len().alias("n"))
    .filter(col("n").gt(1))
    .sort("email", false, true)
    .collect(),
);

// The key is every column named: name and email together find only Bo.
await print(
  await people
    .groupBy(["name", "email"])
    .agg(len().alias("n"))
    .filter(col("n").gt(1))
    .sort(["name", "email"], false, true)
    .collect(),
);

// A window count keeps every row of each duplicated group, whole. The
// first filter leaves out the rows with no email.
await print(
  await people
    .filter(col("email").isNotNull())
    .withColumns(len().over("email").alias("n"))
    .filter(col("n").gt(1))
    .select("id", "name", "email")
    .sort("id")
    .collect(),
);

// Only the extra copies: number the rows of each group, in id order, and
// keep the later ones, so the first row of a group is not reported.
await print(
  await people
    .withColumns(col("id").cumCount().over({ partitionBy: ["name", "email"], orderBy: "id" }).alias("rn"))
    .filter(col("rn").gt(1))
    .select("id", "name", "email")
    .sort("id")
    .collect(),
);
