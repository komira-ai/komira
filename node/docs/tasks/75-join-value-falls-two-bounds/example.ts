import { writeFileSync } from "node:fs";

import { col, scanCsv, type Result } from "@komira-ai/komira";

writeFileSync("readings.csv", "id,reading\n1,5\n2,10\n3,19\n4,25\n5,40\n");
writeFileSync("bands.csv", "band,lo,hi\nlow,0,9\nmid,10,19\nhigh,20,29\n");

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

// A range join: a cross join pairs every reading with every band, and a
// filter keeps the pairs whose bounds contain the reading. The two
// comparisons include both bounds.
const pairs = scanCsv("readings.csv").join(scanCsv("bands.csv"), { how: "cross" });
await print(await pairs
  .filter(col("reading").gtEq(col("lo")).and(col("reading").ltEq(col("hi"))))
  .sort("id")
  .select("id", "reading", "band")
  .collect());

// The same join with the upper bound excluded.
await print(await pairs
  .filter(col("reading").gtEq(col("lo")).and(col("reading").lt(col("hi"))))
  .sort("id")
  .select("id", "band")
  .collect());
