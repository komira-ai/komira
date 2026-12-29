import { writeFileSync } from "node:fs";

import { DataType, col, lit, scanCsv, when, type Result } from "@komira-ai/komira";

// Daily sales, one row per step t.
writeFileSync("sales.csv", "t,sales\n1,10\n2,13\n3,13\n4,9\n");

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

// shift(1) looks at the previous row in the window's order, shift(-1) at the
// next one; both read NULL where there is no such row. The change from the
// previous row is the value minus its shift(1).
const steps = scanCsv("sales.csv").withColumns(
  col("sales").shift(1).over({ orderBy: "t" }).alias("prev"),
  col("sales").shift(-1).over({ orderBy: "t" }).alias("nxt"),
);
await print(
  await steps
    .withColumns(col("sales").sub(col("prev")).alias("change"))
    .select("t", "sales", "prev", "nxt", "change")
    .sort("t")
    .collect(),
);

// The change as a whole percent of the previous value (round() gives a
// Float64, which the cast makes an integer), and the direction as a word.
await print(
  await steps
    .withColumns(
      col("sales")
        .sub(col("prev"))
        .cast(DataType.Float64)
        .mul(100)
        .div(col("prev"))
        .round(0)
        .cast(DataType.Int64)
        .alias("pct"),
      when(col("prev").isNull())
        .then(lit("first"))
        .when(col("sales").gt(col("prev")))
        .then(lit("up"))
        .when(col("sales").lt(col("prev")))
        .then(lit("down"))
        .otherwise(lit("same"))
        .alias("direction"),
    )
    .select("t", "sales", "pct", "direction")
    .sort("t")
    .collect(),
);
