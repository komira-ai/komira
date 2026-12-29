import { writeFileSync } from "node:fs";

import { col, lit, scanCsv, when, type Result } from "@komira-ai/komira";

// A small CSV file. Prices are whole numbers of cents.
writeFileSync("items.csv", "name,price,qty\nana,1050,4\nbo,325,9\ncy,800,16\n");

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

const items = scanCsv("items.csv");

// A function of a column is an expression in select, and the engine runs it
// over every value of the column.
await print(
  await items
    .select(
      "name",
      col("name").str.toUpperCase().alias("shout"),
      col("name").str.lenChars().alias("letters"),
      col("name").str.replaceAll("a", "4", true).alias("swapped"),
      col("price").mul(2).alias("double_price"),
      col("qty").sub(10).abs().alias("gap"),
      when(col("price").gt(500)).then(lit("high")).otherwise(lit("low")).alias("band"),
    )
    .sort("name")
    .collect(),
);

// A function of a column can also filter rows, or feed an aggregate.
await print(await items.filter(col("name").str.lenChars().gt(2)).select("name").sort("name").collect());
await print(
  await items
    .select(
      col("qty").sub(10).abs().sum().alias("total_gap"),
      col("name").str.lenChars().max().alias("longest"),
    )
    .collect(),
);
