import { writeFileSync } from "node:fs";

import { col, lit, scanCsv, when, type Result } from "@komira-ai/komira";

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

const readings = scanCsv("readings.csv");

// isNull finds the rows with a missing value.
await print(await readings.filter(col("score").isNull()).select("id").sort("id").collect());

// Summing isNull counts the missing values of each column.
await print(
  await readings
    .select(
      col("city").isNull().sum().alias("city_missing"),
      col("score").isNull().sum().alias("score_missing"),
      col("qty").isNull().sum().alias("qty_missing"),
    )
    .collect(),
);

// fillNull puts a value where one is missing.
await print(
  await readings
    .select(
      "id",
      col("city").fillNull("unknown").alias("city"),
      col("score").fillNull(0).alias("score"),
      col("qty").fillNull(0).alias("qty"),
    )
    .sort("id")
    .collect(),
);

// A column that says whether a value is present.
await print(
  await readings
    .select("id", when(col("score").isNull()).then(lit("no")).otherwise(lit("yes")).alias("has_score"))
    .sort("id")
    .collect(),
);
