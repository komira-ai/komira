import { writeFileSync } from "node:fs";

import { DataType, col, scanCsv, type Result } from "@komira-ai/komira";

// A small CSV file of whole numbers: tenths is a length in tenths of a metre.
writeFileSync("items.csv", "id,tenths,qty\n1,25,3\n2,35,4\n3,100,5\n");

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

const items = scanCsv("items.csv").sort("id");

// cast(type) changes a column's type. An integer goes to text with Utf8 and
// to another integer width with Int32 or Int64.
await print(await items.select(
  col("id").cast(DataType.Utf8).alias("id_text"),
  col("qty").cast(DataType.Int64).alias("qty_big"),
  col("qty").cast(DataType.Int32).alias("qty_int"),
).collect());

// A number goes through Float64 and back to Int64: the cast to Int64 drops
// the fraction, so round(0) comes first, which rounds a half to the even
// integer: 2.5 gives 2 and 3.5 gives 4.
await print(await items.select(
  "id",
  col("tenths").cast(DataType.Float64).div(10).round(0).cast(DataType.Int64).alias("metres"),
).collect());
