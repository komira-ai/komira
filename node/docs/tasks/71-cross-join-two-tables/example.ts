import { writeFileSync } from "node:fs";

import { col, len, scanCsv, type Result } from "@komira-ai/komira";

writeFileSync("sizes.csv", "size\nS\nM\nL\n");
writeFileSync("colors.csv", "color,code\nred,1\nblue,2\n");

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

const sizes = scanCsv("sizes.csv");
const colors = scanCsv("colors.csv");

// how: "cross" pairs every row of one frame with every row of the other, and
// takes no keys: 3 sizes and 2 colors give 6 rows.
await print(await sizes.join(colors, { how: "cross" }).select("size", "color", "code").sort(["size", "color"]).collect());

// The number of rows of the cross join is the product of the two counts.
await print(await sizes.join(colors, { how: "cross" }).select(len().alias("n")).collect());

// When one side is empty, so is the cross join: no color has code 5.
await print(await sizes.join(colors.filter(col("code").eq(5)), { how: "cross" }).select(len().alias("n")).collect());
